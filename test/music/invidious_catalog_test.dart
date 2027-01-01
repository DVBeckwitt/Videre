import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/globals.dart';
import 'package:clipious/music/models/music_similar_radio_preferences.dart';
import 'package:clipious/music/services/music_similarity_provider.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/models/music_artist_page.dart';
import 'package:clipious/music/models/music_catalog_search.dart';
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/music/models/music_charts.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_playlist.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/models/ranked_music_chart.dart';
import 'package:clipious/music/models/song_artwork.dart';
import 'package:clipious/music/services/invidious_music_catalog_service.dart';
import 'package:clipious/music/services/playlist_import_matcher.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_chart_playback.dart';
import 'package:clipious/music/services/music_availability_history.dart';
import 'package:clipious/music/services/music_discover_cache.dart';
import 'package:clipious/music/services/music_genre_recording.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/services/music_song_radio.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/gateway_context.dart';
import 'package:clipious/network/gateway_session_bridge.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/notifications/models/db/channel_notifications.dart';
import 'package:clipious/player/audio_playback_sources.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/playlists/services/playlist_progress.dart';
import 'package:clipious/recommendations/candidate_sources.dart';
import 'package:clipious/recommendations/recommendation_models.dart';
import 'package:clipious/search/models/search_results.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart' show ProgressiveAudioSource;
import 'package:logging/logging.dart';

import '../support/media_companion_transport.dart';
import 'music_recommendation_playability_fixture.dart';

const _songId = 'dQw4w9WgXcQ';
const _channelId = 'UC0123456789012345678901';
const _playlistId = 'PLtest_music';
const _albumId = 'OLAK5uy_same_name';

class _VersionCatalogApi extends Service {
  final List<Video> listings;
  final Map<String, Video> details;
  final detailRequests = <String>[];

  _VersionCatalogApi(this.listings, this.details);

  @override
  Future<SearchResults> searchMusic(String query, SearchType type,
      Server server, Future<void> Function() beforeRequest) async {
    await beforeRequest();
    return SearchResults()..videos = listings;
  }

  @override
  Future<Video> getCatalogSongVideo(
      String videoId,
      Server server,
      VideoLoadObserver? observer,
      Future<void> Function() beforeRequest) async {
    await beforeRequest();
    detailRequests.add(videoId);
    return details[videoId]!;
  }
}

Map<String, Object?> _song({int index = 0, String id = _songId}) => {
      'type': 'video',
      'videoId': id,
      'title': 'Test song',
      'author': 'Test artist',
      'authorId': _channelId,
      'lengthSeconds': 212,
      'index': index,
      'videoThumbnails': [
        {
          'url': '/vi/$id/mqdefault.jpg',
          'width': 320,
          'height': 180,
        }
      ],
    };

String _discoveryId(int index) => index.toString().padLeft(11, 'v');

Map<String, Object?> _musicVideo(String id,
        {String title = 'Test artist - Test song (Official Music Video)',
        String author = 'Test artist',
        String authorId = _channelId,
        bool playable = false}) =>
    {
      ..._song(id: id),
      'title': title,
      'author': author,
      'authorId': authorId,
      'genre': 'Music',
      if (playable)
        'formatStreams': [
          {
            'url': 'https://invidious.example/videoplayback?itag=18&id=$id',
            'itag': '18',
            'type': 'video/mp4; codecs="avc1.42001E, mp4a.40.2"',
            'quality': 'medium',
            'resolution': '360p',
            'size': '640x360',
          },
        ],
    };

Future<Video> _playingSong({bool artTrack = true}) async =>
    Video.fromJson(artTrack
            ? _musicVideo(_songId,
                title: 'Test song',
                author: 'Test artist - Topic',
                playable: true)
            : _musicVideo(_songId, playable: true))
        .copyWith(
            musicMetadata: MusicMetadata(
                title: 'Test song',
                artist: 'Test artist',
                isArtTrack: artTrack),
            playbackConnection:
                BackendPlayback(await db.getCurrentlySelectedServer()));

Map<String, Object?> _discoveryVideo(int index, {String? genre = 'Music'}) => {
      ..._song(id: _discoveryId(index)),
      'title': 'Discovered song $index',
      'genre': genre,
    };

Map<String, Object?> _genreVideo(int index, {String? genre = 'Music'}) => {
      ..._discoveryVideo(index, genre: genre),
      'author': 'Test artist - Topic',
      'description': 'Provided to YouTube by Test label\n\n'
          'Discovered song $index · Test artist\n\n'
          'Test album\n\n℗ Test label\n\nAuto-generated by YouTube.',
    };

Map<String, Object?> _channel() => {
      'type': 'channel',
      'author': 'Test artist',
      'authorId': _channelId,
      'authorUrl': '/channel/$_channelId',
      'authorThumbnails': <Object>[],
      'subCount': 10,
      'autoGenerated': false,
      'description': 'Artist channel',
      'tabs': ['videos', 'releases'],
    };

Map<String, Object?> _playlist({List<Object>? songs, int count = 3}) => {
      'type': 'playlist',
      'playlistId': _playlistId,
      'title': 'Test playlist',
      'author': 'Test curator',
      'videoCount': count,
      'videos': songs ?? [_song()],
    };

http.Response _json(Object body, http.Request request) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
        request: request, headers: {'content-type': 'application/json'});

class _UnimplementedCatalog extends MusicCatalogService {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MockClient client;
  late InvidiousMusicCatalogService catalog;
  late Future<http.Response> Function(http.Request) respond;
  final requests = <http.Request>[];

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    usePlayableMusicFixtures(db);
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    await db.upsertServer(const Server(url: 'https://invidious.example'));
    requests.clear();
    respond = (request) async => _json([], request);
    client = MockClient((request) async {
      requests.add(request);
      return respond(request);
    });
    catalog = InvidiousMusicCatalogService(api: Service(httpClient: client));
  });

  tearDown(() async {
    client.close();
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    await db.close();
  });

  test('playlist import checks a missing ID once per row and again on retry',
      () async {
    const row = (
      title: 'Test song',
      artist: 'Test artist',
      album: 'Record',
      durationSeconds: 212,
      sourceId: 'exported'
    );
    var restored = false;
    respond = (request) async {
      final listing = {
        ..._song(),
        'author': 'Test artist - Topic',
        'isListed': true
      };
      if (request.url.path == '/api/v1/search') {
        return _json([listing], request);
      }
      expect(request.url.path, '/api/v1/videos/$_songId');
      if (!restored) {
        return http.Response('{"error":"Video unavailable"}', 404,
            request: request, headers: {'content-type': 'application/json'});
      }
      return _json({
        ...listing,
        'genre': 'Music',
        'description':
            'Provided to YouTube by Example\n\nTest song · Test artist\n\nRecord\n\n℗ 2026 Example\n\nAuto-generated by YouTube.'
      }, request);
    };
    final matcher = PlaylistImportMatcher(
        catalog: catalog,
        database: db,
        profileId: db.profileId,
        isCurrent: () => true);
    final missing = await matcher.match(row);
    expect(missing.status, PlaylistMatchStatus.unavailable);
    expect(
        requests
            .where((r) => r.url.path == '/api/v1/search')
            .map((r) => r.url.queryParameters['q']),
        [
          'Test song Test artist',
          'Test song Test artist Record',
          'Test song Test artist Topic'
        ]);
    expect(requests.where((r) => r.url.path == '/api/v1/videos/$_songId'),
        hasLength(1));
    restored = true;
    requests.clear();
    expect((await matcher.match(row, retry: true)).selected?.videoId, _songId);
    expect(requests.where((r) => r.url.path == '/api/v1/videos/$_songId'),
        hasLength(1));
  });

  const musicPrimary = Server(
      id: 'music-primary',
      name: 'Music primary',
      url: 'https://music-primary.example',
      customHeaders: {'x-activity-account': 'music'});
  const musicBackup = Server(
      id: 'music-backup',
      name: 'Music backup',
      url: 'https://music-backup.example',
      customHeaders: {'x-activity-account': 'backup'});

  Future<void> setMusicSource() async {
    await db.upsertServer(musicPrimary);
    await db.upsertServer(musicBackup);
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.music,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(musicPrimary),
            backups: [InstanceActivityPreferences.choiceId(musicBackup)]));
  }

  group('public Top 100 charts', () {
    final chartId = musicCharts.first.playlistId;

    setUp(() async {
      await setMusicSource();
      await db.useServer(musicBackup);
      await db.saveSetting(SettingsValue(browsingCountry, 'JP'));
    });

    Map<String, Object?> chart(List<Object> rows,
            {required int count, bool isListed = true, String? id}) =>
        {
          ..._playlist(songs: rows, count: count),
          'playlistId': id ?? chartId,
          'title': 'Top 100',
          'isListed': isListed,
        };

    String? requestedPage(http.Request request) {
      expect(request.url.origin, musicPrimary.url);
      expect(request.headers['x-activity-account'], 'music');
      expect(request.url.path, '/api/v1/playlists/$chartId');
      expect(request.url.queryParameters['region'], 'JP');
      expect(request.url.queryParameters['local'], 'true');
      return request.url.queryParameters['page'];
    }

    Map<String, Object?> rankedSong(int rank, {String? id}) => {
          ..._song(index: rank, id: id ?? _discoveryId(rank)),
          'title': 'Rank ${rank + 1}',
        };

    MusicDiscoverCache chartCache() =>
        MusicDiscoverCache.forProfile(db, db.profileId,
            source: db.getAccount(musicPrimary.accountId)!,
            country: 'JP',
            filters: MusicDiscoverCache.filterFingerprint(db),
            proxy: NetworkProxy.instance.config);

    group('editorial genre playlists', () {
      const id = 'RDCLAK5uy_mv1P2oVguxLCIDXavV-jcDG1lQyukfSpo';
      const publisher = 'UC-9-kyTW8ZkZNDHQJ6FgpwQ';
      const row = {
        'type': 'playlist',
        'playlistId': id,
        'author': 'YouTube Music',
        'authorId': publisher,
        'title': 'Classical Essentials',
        'videoCount': 58,
      };
      final lookalikes = [
        {...row, 'type': 'video'},
        {...row, 'playlistId': 'PL$id'},
        {...row, 'playlistId': '${id}x'},
        {...row, 'authorId': _channelId},
        {...row, 'authorId': ''},
        {...row, 'title': 'Neoclassical Essentials'},
        {...row, 'videoCount': 0},
      ];
      Map<String, Object?> page({String author = ''}) => {
            ...row,
            'authorId': author,
            'isListed': true,
            'videos': [
              {
                ...rankedSong(0, id: _discoveryId(100)),
                'title': '[Private video]'
              },
              {
                ...rankedSong(1, id: _discoveryId(101)),
                'title': '[Deleted video]'
              },
              {...rankedSong(2, id: _discoveryId(0)), 'isListed': true},
              for (var i = 0; i < 55; i++)
                {...rankedSong(i + 3, id: _discoveryId(i)), 'isListed': true},
            ],
          };

      Future<List<MusicTrack>> load() =>
          catalog.getEditorialGenreSongs('classical', isCurrent: () => true);

      String? query(http.Request request) {
        expect(request.url.origin, musicPrimary.url);
        expect(request.headers['x-activity-account'], 'music');
        expect(request.url.queryParameters['region'], 'JP');
        expect(request.url.queryParameters['page'], '1');
        if (request.url.path == '/api/v1/search') {
          expect(request.url.queryParameters['type'], 'playlist');
          return request.url.queryParameters['q'];
        }
        expect(request.url.path, '/api/v1/playlists/$id');
        return null;
      }

      for (final fallback in [false, true]) {
        test(
            'admits 50 distinct public recordings in order (fallback=$fallback)',
            () async {
          final calls = <String?>[];
          respond = (request) async {
            final search = query(request);
            calls.add(search);
            if (search == null) {
              return _json(page(author: fallback ? publisher : ''), request);
            }
            return _json([
              ...lookalikes,
              if (!fallback || search == 'classical essentials') row,
            ], request);
          };
          final tracks = await load();
          expect(tracks.length, greaterThanOrEqualTo(50));
          expect(tracks.map((track) => track.videoId),
              List.generate(tracks.length, _discoveryId));
          expect(
              calls, ['classical', if (fallback) 'classical essentials', null]);
        });
      }

      group('editorial mix continuation', () {
        final snapshots = <List<MusicTrack>>[];
        final tails = <String>[];
        Map<String, Object?> mix(int start) => {
              'mixId': id,
              'title': 'Classical Essentials',
              'videos': [
                for (var i = start; i <= start + 10; i++) rankedSong(i)
              ],
            };

        Future<List<MusicTrack>> loadMix(
            Map<String, Object?> Function(int) next) {
          snapshots.clear();
          tails.clear();
          respond = (request) async {
            expect(request.method, 'GET');
            if (!request.url.path.startsWith('/api/v1/mixes/')) {
              return query(request) == null
                  ? _json(mix(0), request)
                  : _json([row], request);
            }
            expect(request.url.origin, musicPrimary.url);
            expect(request.headers['x-activity-account'], 'music');
            expect(request.url.path, '/api/v1/mixes/$id');
            expect(request.url.queryParameters['region'], 'JP');
            tails.add(request.url.queryParameters['continuation']!);
            return _json(next(tails.length * 10), request);
          };
          return catalog.getEditorialGenreSongs('classical',
              isCurrent: () => true, onPartialResults: snapshots.add);
        }

        test('five overlapping batches reach 50 ordered songs', () async {
          final tracks = await loadMix(mix);
          expect(tracks.length, inInclusiveRange(50, 51));
          expect(tracks.map((song) => song.videoId),
              List.generate(tracks.length, _discoveryId));
          expect(tails, [
            for (final i in [10, 20, 30, 40]) _discoveryId(i)
          ]);
          expect(requests, hasLength(6));
          expect(snapshots.map((songs) => songs.length),
              [11, 21, 31, 41, tracks.length]);
          for (final songs in snapshots) {
            expect(songs.map((song) => song.videoId),
                List.generate(songs.length, _discoveryId));
          }
        });

        test('a long classical work stays eligible without moving the mix tail',
            () async {
          final tracks = await loadMix((start) => {
                ...mix(start),
                'videos': [
                  for (var i = start; i <= (start == 10 ? 20 : 49); i++)
                    if (i == 11)
                      {
                        ...rankedSong(i),
                        'title': 'Symphony No. 9',
                        'lengthSeconds': 7500,
                      }
                    else
                      rankedSong(i),
                ],
              });
          expect(tails, [_discoveryId(10), _discoveryId(20)]);
          expect(snapshots.map((songs) => songs.length), [11, 21, 50]);
          expect(tracks.map((song) => song.videoId), [
            for (var i = 0; i <= 10; i++) _discoveryId(i),
            for (var i = 12; i <= 20; i++) _discoveryId(i),
            _discoveryId(11),
            for (var i = 21; i < 50; i++) _discoveryId(i),
          ]);
        });

        test('an all-set page advances to songs until a prior tail returns',
            () async {
          final tracks = await loadMix((start) {
            if (start == 10) {
              return {
                ...mix(start),
                'videos': [
                  {
                    ...rankedSong(20),
                    'title': 'Classical Music DJ Set',
                    'lengthSeconds': 7200,
                  },
                ],
              };
            }
            return start == 20 ? mix(21) : mix(0);
          });
          final expected = [
            for (var i = 0; i <= 10; i++) _discoveryId(i),
            for (var i = 21; i <= 31; i++) _discoveryId(i),
          ];
          expect(tracks.map((song) => song.videoId), expected);
          expect(snapshots.map((songs) => songs.length), [11, 22]);
          expect(tails, [_discoveryId(10), _discoveryId(20), _discoveryId(31)]);
        });

        test('a duplicate tail ends the mix without reloading the same page',
            () async {
          final tracks = await loadMix((_) => mix(0));
          expect(tracks.map((song) => song.videoId),
              List.generate(11, _discoveryId));
          expect(tails, [_discoveryId(10)]);
          // The alternate query returns the same playlist and is not opened.
          expect(requests, hasLength(4));
        });

        for (final (field, value) in <(String, Object)>[
          ('mixId', 'RDCLAK5uy_mv1P2oVguxLCIDXavV-jcDG1lQyukfSpa'),
          ('isListed', false),
        ]) {
          test('a changed $field on a later batch blocks publication',
              () async {
            await expectLater(
                loadMix(
                    (start) => {...mix(start), if (start == 20) field: value}),
                throwsA(isA<MusicPlaylistAccessChanged>()));
            expect(tails, [_discoveryId(10), _discoveryId(20)]);
            expect(snapshots.map((songs) => songs.length), [11, 21]);
            expect(requests, hasLength(4));
          });
        }
      });

      test('never opens a playlist from a lookalike search row', () async {
        respond = (request) async => _json(lookalikes, request);
        expect(await load(), isEmpty);
        expect(requests.map(query), ['classical', 'classical essentials']);
      });

      test('short and overlapping editorial lists fill distinct slots',
          () async {
        final alternate = id.replaceRange(id.length - 1, id.length, 'b');
        respond = (request) async {
          expect(request.url.queryParameters['page'], '1');
          final route = request.url.path;
          if (route == '/api/v1/search') {
            expect(request.url.queryParameters['q'], 'lofi beats');
            expect(request.url.queryParameters['region'], 'JP');
            return _json([
              {...row, 'title': 'Lofi Loft'},
              {...row, 'playlistId': alternate, 'title': 'Lo-Fi Essentials'},
            ], request);
          }
          final first = route == '/api/v1/playlists/$id';
          if (!first) expect(route, '/api/v1/playlists/$alternate');
          return _json({
            ...page(),
            'playlistId': first ? id : alternate,
            'title': first ? 'Lofi Loft' : 'Lo-Fi Essentials',
            'videos': [
              for (var i = first ? 0 : 9; i < (first ? 10 : 50); i++)
                rankedSong(i),
            ],
          }, request);
        };
        final tracks = await catalog.getEditorialGenreSongs('lo-fi',
            isCurrent: () => true);
        expect(tracks.map((song) => song.videoId),
            List.generate(50, _discoveryId));
        expect(requests, hasLength(3));
      });

      test(
          'a missing mix continuation keeps songs and fills from the next playlist',
          () async {
        final nextId = id.replaceRange(id.length - 1, id.length, 'b');
        respond = (request) async {
          final path = request.url.path;
          if (path == '/api/v1/search') {
            return _json([
              row,
              {...row, 'playlistId': nextId}
            ], request);
          }
          if (path == '/api/v1/playlists/$id') {
            return _json({
              'mixId': id,
              'title': 'Classical Essentials',
              'videos': [for (var i = 0; i < 11; i++) rankedSong(i)],
            }, request);
          }
          if (path == '/api/v1/mixes/$id') {
            return http.Response('Missing', 404, request: request);
          }
          expect(path, '/api/v1/playlists/$nextId');
          return _json({
            ...page(),
            'playlistId': nextId,
            'videos': [for (var i = 10; i < 50; i++) rankedSong(i)],
          }, request);
        };
        expect((await load()).map((song) => song.videoId),
            List.generate(50, _discoveryId));
        expect(requests, hasLength(4));
      });

      test('a retired pinned playlist does not prevent editorial discovery',
          () async {
        await db.saveSetting(SettingsValue(browsingCountry, 'US'));
        final pin = usMusicGenrePlaylists['classical']!;
        respond = (request) async {
          if (request.url.path == '/api/v1/playlists/${pin.id}') {
            return http.Response('Gone', 410, request: request);
          }
          if (request.url.path == '/api/v1/search') {
            return _json([row], request);
          }
          expect(request.url.path, '/api/v1/playlists/$id');
          return _json(page(), request);
        };
        expect((await load()).length, greaterThanOrEqualTo(50));
        expect(requests, hasLength(3));
      });

      for (final code in [403, 429, 404]) {
        test('editorial refusal or cooldown stops before other sources ($code)',
            () async {
          await db.saveSetting(SettingsValue(browsingCountry, 'US'));
          respond = (request) async => http.Response('Stop', code,
              request: request,
              headers: {if (code == 404) 'retry-after': '30'});
          await expectLater(load(), throwsA(isA<InvidiousServiceError>()));
          expect(requests, hasLength(1));
        });
      }

      test('editorial pages offer 50 shorter songs before long recordings',
          () async {
        await db.saveSetting(SettingsValue(browsingCountry, 'US'));
        final source = usMusicGenrePlaylists['reggae']!;
        respond = (request) async {
          expect(request.url.path, '/api/v1/playlists/${source.id}');
          return _json({
            ...page(author: source.publisher),
            'playlistId': source.id,
            'title': 'Reggae',
            'videoCount': 52,
            'videos': [
              {...rankedSong(0), 'lengthSeconds': 3736},
              {...rankedSong(1), 'lengthSeconds': 1199},
              {...rankedSong(2), 'lengthSeconds': 1200},
              for (var i = 3; i < 52; i++) rankedSong(i),
            ],
          }, request);
        };
        final snapshots = <List<MusicTrack>>[];
        final tracks = await catalog.getEditorialGenreSongs('reggae',
            isCurrent: () => true,
            onPartialResults: snapshots.add,
            hasEnoughRecordings: (songs) async => songs.length >= 50);
        final expected = [
          _discoveryId(1),
          for (var i = 3; i < 52; i++) _discoveryId(i),
        ];
        expect(snapshots.single.map((song) => song.videoId), expected);
        expect(tracks.map((song) => song.videoId), expected);
        expect(requests, hasLength(1));
      });

      for (final rejectFirst in [true, false, null]) {
        test(
            'editorial recording alternatives respect admission (reject=$rejectFirst)',
            () async {
          await db.saveSetting(SettingsValue(browsingCountry, 'US'));
          final source = usMusicGenrePlaylists['blues']!;
          respond = (request) async {
            if (request.url.path != '/api/v1/playlists/${source.id}') {
              return request.url.path == '/api/v1/search'
                  ? _json([], request)
                  : http.Response('Missing', 404, request: request);
            }
            return _json({
              ...page(author: source.publisher),
              'playlistId': source.id,
              'title': 'Blues Music Playlist',
              'videoCount': 52,
              'videos': [
                _genreVideo(0),
                for (var i = 0; i < 2; i++)
                  {..._genreVideo(0), 'videoId': _discoveryId(50)},
                for (var i = 1; i < 50; i++) _genreVideo(i),
              ],
            }, request);
          };
          final offers = <List<String>>[];
          final rows = await catalog.getEditorialGenreSongs('blues',
              isCurrent: () => true,
              hasEnoughRecordings: rejectFirst == null
                  ? null
                  : (snapshot) async {
                      final ids = snapshot.map((song) => song.videoId).toList();
                      offers.add(ids);
                      return ids
                              .where(
                                  (id) => !rejectFirst || id != _discoveryId(0))
                              .length >=
                          50;
                    });
          final first = [for (var i = 0; i < 50; i++) _discoveryId(i)];
          final expected = [
            ...first,
            if (rejectFirst == true) _discoveryId(50)
          ];
          expect(offers, [
            if (rejectFirst != null) first,
            if (rejectFirst == true) expected
          ]);
          expect(rows.map((track) => track.videoId), expected);
          expect(requests, hasLength(1));
        });
      }

      test('editorial duplicates require matching credits, duration and album',
          () async {
        await db.saveSetting(SettingsValue(browsingCountry, 'US'));
        final source = usMusicGenrePlaylists['blues']!;
        final original = _genreVideo(0);
        final description = original['description'] as String;
        final deluxe = description.replaceFirst('Test album', 'Deluxe');
        final duet =
            description.replaceFirst('Test artist', 'Test artist · Guest');
        final videos = [
          original,
          {...original, 'videoId': _discoveryId(1), 'lengthSeconds': 214},
          {...original, 'videoId': _discoveryId(2), 'lengthSeconds': 215},
          for (final (index, text)
              in [deluxe, deluxe, duet, duet, null, null].indexed)
            {
              ...original,
              'videoId': _discoveryId(index + 3),
              'description': text,
            },
          for (var i = 9; i <= 51; i++) _genreVideo(i),
        ];
        respond = (request) async => _json({
              ...page(author: source.publisher),
              'playlistId': source.id,
              'title': 'Blues Music Playlist',
              'videoCount': videos.length,
              'videos': videos,
            }, request);
        final songs = await catalog.getEditorialGenreSongs('blues',
            isCurrent: () => true);
        expect(songs.map((song) => song.videoId), [
          for (var i = 0; i <= 51; i++)
            if (i != 1 && i != 4) _discoveryId(i),
        ]);
        expect(requests.single.url.path, '/api/v1/playlists/${source.id}');
      });

      test('a large genre page can supply the last song beyond row 200',
          () async {
        await db.saveSetting(SettingsValue(browsingCountry, 'US'));
        final source = usMusicGenrePlaylists['blues']!;
        respond = (request) async {
          expect(request.url.path, '/api/v1/playlists/${source.id}');
          return _json({
            ...page(author: source.publisher),
            'playlistId': source.id,
            'title': 'Blues Music Playlist',
            'videoCount': 201,
            'videos': [
              for (var i = 0; i < 49; i++) rankedSong(i),
              for (var i = 49; i < 200; i++)
                {...rankedSong(i), 'title': 'Full Album $i'},
              rankedSong(200),
            ],
          }, request);
        };
        final songs = await catalog.getEditorialGenreSongs('blues',
            isCurrent: () => true);
        expect(songs, hasLength(50));
        expect(songs.last.videoId, _discoveryId(200));
        expect(requests, hasLength(1));
      });

      for (final changed in [false, true]) {
        test(
            'a filtered hundred-row genre playlist checks the next page '
            '(publisher changed=$changed)', () async {
          await db.saveSetting(SettingsValue(browsingCountry, 'US'));
          final source = usMusicGenrePlaylists['blues']!;
          final pages = <String>[];
          respond = (request) async {
            if (request.url.path == '/api/v1/search') {
              return _json([], request);
            }
            expect(request.url.path, '/api/v1/playlists/${source.id}');
            final number = request.url.queryParameters['page']!;
            pages.add(number);
            final second = number == '2';
            return _json({
              ...page(
                  author: second && changed ? _channelId : source.publisher),
              'playlistId': source.id,
              'title': 'Blues Music Playlist',
              'videoCount': 110,
              'videos': [
                if (!second) ...[
                  for (var i = 0; i < 40; i++) rankedSong(i),
                  for (var i = 40; i < 100; i++)
                    {...rankedSong(i), 'title': 'Full Album $i'},
                ] else
                  for (var i = 100; i < 110; i++) rankedSong(i),
              ],
            }, request);
          };
          final snapshots = <int>[];
          final load = catalog.getEditorialGenreSongs('blues',
              isCurrent: () => true,
              onPartialResults: (songs) => snapshots.add(songs.length));
          if (changed) {
            await expectLater(load, throwsA(isA<MusicPlaylistAccessChanged>()));
            expect(snapshots, [40]);
          } else {
            final result = await load;
            expect(snapshots, [40, 50]);
            expect(result.map((song) => song.videoId).toSet(), hasLength(50));
          }
          expect(pages, ['1', '2']);
          expect(requests, hasLength(2));
        });
      }

      // Source ranges are half-open. The shared ranks 98 and 99 are private.
      const overlapping = [(0, 100), (98, 198), (198, 199)];
      for (final (mode, total, ranges, expected) in [
        ('short pages', 50, [(0, 40), (40, 50)], [40, 50]),
        ('private overlap', 199, overlapping, [40, 49, 50]),
        (
          'repeated tail',
          201,
          [(0, 100), (100, 200), (200, 201)],
          [40, 49, 50]
        ),
        ('revoked tail', 199, overlapping, [40, 49]),
        ('repeated window', 201, [(0, 100), (0, 100)], [40]),
        ('three page limit', 50, [(0, 10), (10, 20), (20, 30)], [10, 20, 30]),
        ('short complete', 40, [(0, 40)], [40]),
      ]) {
        test('numbered genre pages respect source positions ($mode)', () async {
          await db.saveSetting(SettingsValue(browsingCountry, 'US'));
          final source = usMusicGenrePlaylists['blues']!;
          final pages = <int>[];
          respond = (request) async {
            if (request.url.path == '/api/v1/search') {
              return _json([], request);
            }
            expect(request.url.path, '/api/v1/playlists/${source.id}');
            expect(request.url.queryParameters['region'], 'US');
            final number = int.parse(request.url.queryParameters['page']!);
            pages.add(number);
            final (start, end) = ranges[number - 1];
            return _json({
              ...page(author: source.publisher),
              'playlistId': source.id,
              'title': 'Blues Music Playlist',
              'isListed': mode != 'revoked tail' || number != 3,
              'videoCount': total,
              'videos': [
                for (var i = start; i < end; i++)
                  if (total <= 50 ||
                      i < 40 ||
                      (i >= 100 && i < 109) ||
                      i == total - 1)
                    rankedSong(i)
                  else if (total == 199 && i >= 98 && i < 100)
                    {...rankedSong(i), 'title': Video.privatePlaceholderTitle}
                  else
                    {
                      ...rankedSong(i, id: i == 199 ? _discoveryId(99) : null),
                      'title': 'Full Album $i',
                    },
              ],
            }, request);
          };
          final snapshots = <int>[];
          final result = catalog.getEditorialGenreSongs('blues',
              isCurrent: () => true,
              onPartialResults: (tracks) => snapshots.add(tracks.length));
          if (mode == 'revoked tail') {
            await expectLater(
                result, throwsA(isA<MusicPlaylistAccessChanged>()));
          } else {
            final songs = await result;
            expect(songs, hasLength(expected.last));
            final lastRank =
                mode == 'repeated window' ? 39 : ranges.last.$2 - 1;
            expect(songs.last.videoId, _discoveryId(lastRank));
          }
          expect(snapshots, expected);
          expect(pages, [for (var i = 1; i <= ranges.length; i++) i]);
        });
      }

      test('each US genre has a direct list before broad search', () {
        final supported = {
          ...usMusicGenreCharts.keys,
          ...usMusicGenrePlaylists.keys,
        };
        expect(supported, containsAll(musicExploreGenres));
        for (final source in [
          ...usMusicGenrePlaylists.values,
          ...usMusicGenreFullPlaylists.values,
        ]) {
          expect(source.id, matches(RegExp(r'^(?:PL|RDCLAK5uy_)[\w-]+$')));
          expect(source.publisher, matches(RegExp(r'^UC[\w-]{22}$')));
        }
        for (final entry in usMusicGenrePlaylists.entries) {
          if (!entry.value.id.startsWith('RDCLAK5uy_')) continue;
          expect(usMusicGenreEditorialTitles[entry.key], isNotEmpty,
              reason: entry.key);
          expect(usMusicGenreFullPlaylists[entry.key]?.id, startsWith('PL'),
              reason: entry.key);
        }
      });

      for (final entry in usMusicGenreEditorialTitles.entries) {
        test('US ${entry.key} reads the audited editorial ID directly',
            () async {
          await db.saveSetting(SettingsValue(browsingCountry, 'US'));
          final pinned = usMusicGenrePlaylists[entry.key]!;
          respond = (request) async {
            expect(request.url.path, '/api/v1/playlists/${pinned.id}');
            expect(request.url.queryParameters['region'], 'US');
            return _json({
              ...page(),
              'playlistId': pinned.id,
              'title': entry.value,
            }, request);
          };
          final songs = await catalog.getEditorialGenreSongs(entry.key,
              isCurrent: () => true);
          expect(songs.length, greaterThanOrEqualTo(50));
          expect(requests, hasLength(1));
        });
      }

      test('NerdVPN uses the public list before its Lo-Fi mix redirect',
          () async {
        const account = Server(
            id: 'nerdvpn',
            url: 'https://invidious.nerdvpn.de/',
            customHeaders: {'X-Instance-Access': 'fixture-access'});
        await db.upsertServer(account);
        await InstanceActivityPreferences.save(
            db,
            InstanceActivity.music,
            InstanceActivityPreference(
                primaryChoice: InstanceActivityPreferences.choiceId(account)));
        await db.saveSetting(SettingsValue(browsingCountry, 'US'));
        final full = usMusicGenreFullPlaylists['lo-fi']!;
        respond = (request) async {
          if (request.url.path != '/api/v1/playlists/${full.id}') {
            return http.Response('Mix unavailable', 500, request: request);
          }
          return _json({
            ...page(author: full.publisher),
            'playlistId': full.id,
            'title': 'Lofi Hip Hop',
          }, request);
        };
        final tracks = await catalog.getEditorialGenreSongs('lo-fi',
            isCurrent: () => true);
        expect(tracks.map((item) => item.videoId).toSet().length,
            greaterThanOrEqualTo(50));
        expect(requests.single.url.host, Uri.parse(account.url).host);
      });

      for (final lookalike in [false, true]) {
        test(
            'US Pop checks a publisherless mix continuation (lookalike=$lookalike)',
            () async {
          await db.saveSetting(SettingsValue(browsingCountry, 'US'));
          final pin = usMusicGenrePlaylists['pop']!;
          final snapshots = <int>[];
          respond = (request) async {
            final first = request.url.path == '/api/v1/playlists/${pin.id}';
            if (!first) {
              expect(request.url.path, '/api/v1/mixes/${pin.id}');
              expect(
                  request.url.queryParameters['continuation'], _discoveryId(0));
            }
            return _json({
              'mixId': pin.id,
              if (first) 'authorId': pin.publisher,
              'title': first
                  ? 'Pop Essentials'
                  : lookalike
                      ? 'Pop Smoke Essentials'
                      : "Today's Pop",
              'videos': [
                if (first)
                  rankedSong(0)
                else
                  for (var i = 1; i < 50; i++) rankedSong(i),
              ],
            }, request);
          };
          final result = catalog.getEditorialGenreSongs('pop',
              isCurrent: () => true,
              onPartialResults: (songs) => snapshots.add(songs.length));
          if (lookalike) {
            await expectLater(
                result, throwsA(isA<MusicPlaylistAccessChanged>()));
          } else {
            expect(await result, hasLength(50));
          }
          expect(snapshots, [1, if (!lookalike) 50]);
          expect(requests, hasLength(2));
        });
      }

      test('US Pop rejects a publisherless lookalike on the first page',
          () async {
        await db.saveSetting(SettingsValue(browsingCountry, 'US'));
        final pin = usMusicGenrePlaylists['pop']!;
        respond = (request) async => _json({
              ...page(),
              'playlistId': pin.id,
              'title': 'Pop Smoke Essentials',
            }, request);
        await expectLater(
            catalog.getEditorialGenreSongs('pop', isCurrent: () => true),
            throwsA(isA<MusicPlaylistAccessChanged>()));
        expect(requests, hasLength(1));
      });

      test(
          'US Pop fills a short publisherless pin from the checked public list',
          () async {
        await db.saveSetting(SettingsValue(browsingCountry, 'US'));
        final pin = usMusicGenrePlaylists['pop']!;
        final full = usMusicGenreFullPlaylists['pop']!;
        respond = (request) async {
          if (request.url.path == '/api/v1/playlists/${pin.id}') {
            return _json({
              ...page(),
              'playlistId': pin.id,
              'title': "Today’s Pop",
              'videoCount': 1,
              'videos': [rankedSong(0)],
            }, request);
          }
          expect(request.url.path, '/api/v1/playlists/${full.id}');
          return _json({
            ...page(author: full.publisher),
            'playlistId': full.id,
            'title': 'Pop Hits',
            'videos': [for (var i = 1; i < 50; i++) rankedSong(i)],
          }, request);
        };
        final tracks =
            await catalog.getEditorialGenreSongs('pop', isCurrent: () => true);
        expect(tracks.map((song) => song.videoId),
            List.generate(50, _discoveryId));
        expect(requests, hasLength(2));
      });

      test('short House mix uses the checked public list before search',
          () async {
        await db.saveSetting(SettingsValue(browsingCountry, 'US'));
        final mix = usMusicGenrePlaylists['house']!;
        final full = usMusicGenreFullPlaylists['house']!;
        respond = (request) async {
          if (request.url.path == '/api/v1/playlists/${mix.id}') {
            return _json({
              ...page(),
              'playlistId': mix.id,
              'title': usMusicGenreEditorialTitles['house'],
              'videos': [for (var i = 0; i < 49; i++) rankedSong(i)],
              'videoCount': 49,
            }, request);
          }
          expect(request.url.path, '/api/v1/playlists/${full.id}');
          return _json({
            ...page(author: full.publisher),
            'playlistId': full.id,
            'title': 'Classic House Bangers',
            'videos': [rankedSong(3), rankedSong(49)],
            'videoCount': 2,
          }, request);
        };
        final tracks = await catalog.getEditorialGenreSongs('house',
            isCurrent: () => true);
        expect(tracks.map((item) => item.videoId).toSet(), hasLength(50));
        expect(requests, hasLength(2));
      });

      for (final genre in ['ambient', 'afrobeats']) {
        test('US $genre requires the curated channel for its recordings',
            () async {
          await db.saveSetting(SettingsValue(browsingCountry, 'US'));
          final pinned = usMusicGenrePlaylists[genre]!;
          respond = (request) async {
            expect(request.url.path, '/api/v1/playlists/${pinned.id}');
            return _json({
              ...page(author: pinned.publisher),
              'playlistId': pinned.id,
              'title': '$genre essentials',
            }, request);
          };
          final tracks = await catalog.getEditorialGenreSongs(genre,
              isCurrent: () => true);
          expect(tracks.length, greaterThanOrEqualTo(50));
          expect(requests, hasLength(1));
        });
      }

      test('US Blues can fill 50 without relying on search order', () async {
        await db.saveSetting(SettingsValue(browsingCountry, 'US'));
        final blues = usMusicGenrePlaylists['blues']!;
        respond = (request) async {
          expect(request.url.path, '/api/v1/playlists/${blues.id}');
          expect(request.url.queryParameters['region'], 'US');
          expect(request.url.origin, musicPrimary.url);
          return _json({
            ...page(author: blues.publisher),
            'playlistId': blues.id,
            'title': 'Blues Music Playlist'
          }, request);
        };
        final songs = await catalog.getEditorialGenreSongs('blues',
            isCurrent: () => true);
        expect(songs.length, greaterThanOrEqualTo(50));
        expect(requests, hasLength(1));
      });

      test('a public curated playlist must still have its original publisher',
          () async {
        await db.saveSetting(SettingsValue(browsingCountry, 'US'));
        respond = (request) async => _json(
            {...page(), 'playlistId': usMusicGenrePlaylists['classical']!.id},
            request);
        await expectLater(load(), throwsA(isA<MusicPlaylistAccessChanged>()));
        expect(requests, hasLength(1));
      });

      test('a full page of user playlists can precede an editorial result',
          () async {
        respond = (request) async {
          if (request.url.queryParameters['page'] == '2') {
            expect(request.url.queryParameters['q'], 'classical');
            return _json([row], request);
          }
          return query(request) == null
              ? _json(page(), request)
              : _json(List.filled(20, lookalikes.first), request);
        };
        expect((await load()).length, greaterThanOrEqualTo(50));
        expect(requests, hasLength(3));
      });

      for (final (genre, label) in [
        ('forró', 'Forró Essentials'),
        ('children’s music', "Children's Music")
      ]) {
        test('recognizes a localized $genre title', () async {
          respond = (request) async => query(request) == null
              ? _json({...page(), 'title': label}, request)
              : _json([
                  {...row, 'title': label}
                ], request);
          final songs = await catalog.getEditorialGenreSongs(genre,
              isCurrent: () => true);
          expect(songs.length, greaterThanOrEqualTo(50));
          expect(requests, hasLength(2));
        });
      }

      for (final (field, value) in <(String, Object?)>[
        ('isListed', false),
        ('isListed', null),
        ('playlistId', 'RDCLAK5uy_mv1P2oVguxLCIDXavV-jcDG1lQyukfSpa'),
        ('authorId', _channelId),
        ('title', 'Neoclassical Essentials'),
        ('title', 'Different Classical Essentials'),
      ]) {
        test('rejects changed page metadata ($field = $value)', () async {
          respond = (request) async => query(request) == null
              ? _json({...page(), field: value}, request)
              : _json([row], request);
          await expectLater(load(), throwsA(isA<MusicPlaylistAccessChanged>()));
          expect(requests, hasLength(2));
        });
      }

      for (final onSearch in [false, true]) {
        test('stops on a cooldown (search=$onSearch)', () async {
          respond = (request) async {
            if (query(request) != null && !onSearch) {
              return _json([row], request);
            }
            return http.Response('Busy', 429,
                request: request, headers: {'retry-after': '60'});
          };
          await expectLater(
              load(),
              throwsA(isA<InvidiousServiceError>()
                  .having((e) => e.statusCode, 'status', 429)
                  .having((e) => e.retryAfter, 'delay',
                      const Duration(seconds: 60))));
          expect(requests, hasLength(onSearch ? 1 : 2));
        });
      }
    });

    test('published genre chart reads 50 public songs in one request',
        () async {
      expect(catalog.genreChartsForMarket('JP'), isEmpty);
      final id = catalog.genreChartsForMarket('US')['jazz']!;
      await db.saveSetting(SettingsValue(browsingCountry, 'US'));
      respond = (request) async {
        expect(request.url.origin, musicPrimary.url);
        expect(request.url.path, '/api/v1/playlists/$id');
        expect(request.url.queryParameters['region'], 'US');
        return _json({
          ...chart(List.generate(50, (i) => rankedSong(i)), count: 50, id: id),
          'authorId': musicChartPublisher,
        }, request);
      };
      final songs = await catalog.getChartSongs(id);
      expect(songs.map((s) => s.videoId), List.generate(50, _discoveryId));
      expect(requests, hasLength(1));
    });

    for (final genre in [true, false]) {
      final name = genre ? 'genre' : 'top';
      test('published $name chart excludes tracklists before projecting songs',
          () async {
        final id =
            genre ? catalog.genreChartsForMarket('US')['jazz']! : chartId;
        final rows = [
          {
            ...rankedSong(0),
            'title': 'Late Shift',
            'lengthSeconds': 1201,
            'description': 'Tracklist:\n0:00 Paper Lantern\n4:00 Glass River',
          },
          {
            ...rankedSong(1),
            'title': 'Concert Hall (Original Mix)',
            'lengthSeconds': 1201,
          },
          {...rankedSong(2), 'title': 'Jazz DJ Set'},
          for (var i = 3; i < 52; i++) rankedSong(i),
        ];
        respond = (request) async => _json({
              ...chart(rows, count: rows.length, id: id),
              'authorId': musicChartPublisher,
            }, request);
        final tracks = await catalog.getChartSongs(id);
        expect(tracks.map((song) => song.playlistIndex),
            [1, for (var i = 3; i < 52; i++) i]);
        expect(requests, hasLength(1));
      });
    }

    test('overlapping chart details disqualify a collection for the whole read',
        () async {
      respond = (request) async {
        final first = requestedPage(request) == '1';
        return _json(
            chart([
              if (first) ...[
                rankedSong(0),
                rankedSong(1)
              ] else ...[
                {
                  ...rankedSong(1),
                  'description':
                      'Tracklist:\n0:00 Paper Lantern\n0:45 Glass River',
                },
                rankedSong(2),
                rankedSong(3, id: _discoveryId(1)),
              ]
            ], count: 4),
            request);
      };
      final tracks = await catalog.getChartSongs(chartId);
      expect(tracks.map((song) => song.playlistIndex), [0, 2]);
      expect(requests, hasLength(2));
    });

    for (final invalid in ['owner', 'private', 'unknown']) {
      test('published genre chart rejects $invalid visibility or owner',
          () async {
        final id = catalog.genreChartsForMarket('US')['jazz']!;
        respond = (request) async => _json({
              ...chart([rankedSong(0)], count: 1, id: id),
              'authorId': invalid == 'owner' ? 'other' : musicChartPublisher,
              'isListed': invalid == 'unknown' ? null : invalid == 'owner',
            }, request);
        await expectLater(catalog.getChartSongs(id),
            throwsA(isA<MusicPlaylistAccessChanged>()));
      });
    }

    for (final openFullChart in [false, true]) {
      final entry = openFullChart ? 'Full chart' : 'Chart preview';

      Future<List<MusicTrack>> load() async {
        if (!openFullChart) return catalog.getChartSongs(chartId);
        final collection = await catalog.getPublicPlaylistProgressively(chartId,
            isCurrent: () => true, onProgress: (_) {});
        expect(collection.catalogAccount?.accountId, musicPrimary.accountId);
        expect(collection.loadingComplete, isTrue);
        return collection.tracks;
      }

      Future<List<MusicTrack>> loadIncomplete() async {
        try {
          await load();
          fail('An incomplete chart must not confirm the refresh.');
        } on MusicChartIncomplete catch (error) {
          return error.tracks;
        }
      }

      test('$entry keeps an unknown recording on the original chart account',
          () async {
        respond = (request) async {
          expect(requestedPage(request), '1');
          return _json(chart([rankedSong(0)], count: 1), request);
        };
        final track = (await load()).single;
        expect(track.toVideo().canRoutePublicly, isFalse);
        expect(track.watchSource?.isProvisionalPlaylistOrigin, isTrue);
        expect(track.watchSource?.resolve(db), musicPrimary);
        expect(requests, hasLength(1));
      });

      test('$entry keeps the last chart when all recordings lack duration',
          () async {
        final cache = chartCache();
        const cached =
            MusicTrack(videoId: _songId, title: 'Cached song', isListed: true);
        await cache.writeChart(chartId, [cached], isCurrent: () => true);
        respond = (request) async => _json(
            chart([
              {...rankedSong(0), 'lengthSeconds': 0},
            ], count: 1),
            request);

        await expectLater(load(), throwsA(isA<MusicChartIncomplete>()));
        expect(cache.readChart(chartId)!.single.videoId, _songId);
        expect(requests, hasLength(1));
      });

      test('$entry accepts charts with only excluded zero-length rows',
          () async {
        await db.saveFilter(VideoFilter(value: 'Rank 4')..hideFromFeed = true);
        respond = (request) async => _json(
            chart([
              {...rankedSong(0), 'lengthSeconds': 0, 'liveNow': true},
              {...rankedSong(1), 'lengthSeconds': 0, 'isUpcoming': true},
              {...rankedSong(2), 'lengthSeconds': 0, 'isListed': false},
              {...rankedSong(3), 'lengthSeconds': 0},
            ], count: 4),
            request);

        expect(await load(), isEmpty);
        expect(requests, hasLength(1));
      });

      test('$entry keeps 99 ranked rows partial when one duration is invalid',
          () async {
        respond = (request) async {
          expect(requestedPage(request), '1');
          return _json(
              chart([
                for (var rank = 99; rank >= 0; rank--)
                  if (rank == 19)
                    {...rankedSong(rank), 'lengthSeconds': 'missing'}
                  else
                    rankedSong(rank),
              ], count: 100),
              request);
        };

        final tracks = await loadIncomplete();
        final ranks = List.generate(100, (rank) => rank)..remove(19);
        expect(tracks.map((track) => track.videoId), ranks.map(_discoveryId));
        expect(tracks.map((track) => track.playlistIndex), ranks);
        expect(requests, hasLength(1));
      });

      test('$entry follows a second ranked page despite a changed total',
          () async {
        respond = (request) async {
          return switch (requestedPage(request)) {
            '1' => _json(
                chart([
                  rankedSong(3),
                  rankedSong(0),
                  {...rankedSong(1), 'isListed': false},
                  {...rankedSong(2), 'title': <String>[]},
                ], count: 8),
                request),
            '2' => _json(
                chart([
                  rankedSong(5),
                  rankedSong(4),
                  rankedSong(7, id: _discoveryId(0)),
                  {...rankedSong(6), 'lengthSeconds': 0},
                ], count: 9),
                request),
            _ => throw StateError('Unexpected extra chart request.'),
          };
        };

        final tracks = await loadIncomplete();
        expect(tracks.map((track) => track.videoId),
            [0, 3, 4, 5].map(_discoveryId));
        expect(tracks.map((track) => track.playlistIndex), [0, 3, 4, 5]);
        expect(tracks.first.title, 'Rank 1');
        expect(requests, hasLength(2));
      });

      test('$entry reads past unusable rows and overlapping page windows',
          () async {
        respond = (request) async {
          final rows = switch (requestedPage(request)) {
            '1' => [rankedSong(1), rankedSong(0)],
            '2' => [
                {...rankedSong(2), 'isListed': false},
                {...rankedSong(3), 'lengthSeconds': 0},
              ],
            '3' => [rankedSong(1), rankedSong(4)],
            '4' => [rankedSong(4), rankedSong(5)],
            _ => throw StateError('Unexpected extra chart request.'),
          };
          return _json(chart(rows, count: 6), request);
        };

        final tracks = await loadIncomplete();
        expect(tracks.map((track) => track.videoId),
            [0, 1, 4, 5].map(_discoveryId));
        expect(tracks.map((track) => track.playlistIndex), [0, 1, 4, 5]);
        expect(requests.map((request) => request.url.queryParameters['page']),
            ['1', '2', '3', '4']);
      });

      for (final mode in [
        'private overlap',
        'rotated private overlap',
        'unindexed private overlap',
        'malformed overlap',
        'revoked tail',
        'distinct private'
      ]) {
        test('$entry counts source ranks before filtering ($mode)', () async {
          final overlap = mode != 'distinct private';
          Map<String, Object?> hidden(int rank) => {
                ...rankedSong(rank),
                if (mode == 'rotated private overlap')
                  'indexId': 'hidden-${requests.length}',
                if (mode == 'unindexed private overlap') 'index': null,
                'title': mode == 'malformed overlap'
                    ? <String>[]
                    : Video.privatePlaceholderTitle,
              };
          respond = (request) async {
            final rows = switch (requestedPage(request)) {
              '1' => [rankedSong(0), hidden(1)],
              '2' => [hidden(overlap ? 1 : 2), rankedSong(overlap ? 2 : 3)],
              '3' when overlap => [rankedSong(3)],
              _ => throw StateError('Unexpected extra chart request.'),
            };
            return _json(
                chart(rows,
                    count: 4,
                    isListed: mode != 'revoked tail' ||
                        requestedPage(request) != '3'),
                request);
          };

          if (mode == 'revoked tail') {
            await expectLater(
                load(), throwsA(isA<MusicPlaylistAccessChanged>()));
            expect(requests, hasLength(3));
            return;
          }
          final tracks = await load();
          expect(tracks.map((track) => track.playlistIndex),
              [0, if (overlap) 2, 3]);
          expect(
              tracks.every(
                  (track) => track.watchSource?.resolve(db) == musicPrimary),
              isTrue);
          expect(requests, hasLength(overlap ? 3 : 2));
        });
      }

      for (final conflict in [false, true]) {
        test(
            '$entry follows overlapping chart slots to rank four '
            '(conflict=$conflict)', () async {
          final cache = chartCache();
          if (conflict) {
            await cache.writeChart(
                chartId,
                const [
                  MusicTrack(videoId: _songId, title: 'Cached', isListed: true),
                ],
                isCurrent: () => true);
          }
          respond = (request) async {
            final rows = switch (requestedPage(request)) {
              '1' => [
                  rankedSong(0),
                  {...rankedSong(1), 'indexId': 'first'},
                ],
              '2' => [
                  {
                    ...rankedSong(1, id: conflict ? _discoveryId(9) : null),
                    'indexId': 'replacement',
                  },
                  rankedSong(2),
                ],
              '3' => [rankedSong(3)],
              _ => throw StateError('Unexpected extra chart request.'),
            };
            return _json(chart(rows, count: 4), request);
          };

          final tracks = conflict ? await loadIncomplete() : await load();
          final ranks = [0, if (!conflict) 1, 2, 3];
          expect(tracks.map((track) => track.playlistIndex), ranks);
          expect(tracks.map((track) => track.videoId), ranks.map(_discoveryId));
          expect(requests, hasLength(3));
          if (conflict) {
            expect(cache.readChart(chartId)!.single.videoId, _songId);
          }
        });
      }

      test('$entry keeps a constant zero index unranked and partial', () async {
        respond = (request) async => _json(
            chart([rankedSong(0), rankedSong(0, id: _discoveryId(1))],
                count: 2),
            request);
        final tracks = await loadIncomplete();
        expect(tracks.map((track) => track.videoId), [0, 1].map(_discoveryId));
        expect(tracks.map((track) => track.playlistIndex), [null, null]);
        expect(requests, hasLength(2));
      });

      test('$entry counts an overlapping chart entry once if its index drops',
          () async {
        final repeated = {...rankedSong(1), 'indexId': 'same'};
        respond = (request) async {
          final rows = switch (requestedPage(request)) {
            '1' => [rankedSong(0), repeated],
            '2' => [
                {...repeated, 'index': null},
                rankedSong(2)
              ],
            '3' => [rankedSong(3)],
            _ => throw StateError('Unexpected extra chart request.'),
          };
          return _json(chart(rows, count: 4), request);
        };
        final tracks = await load();
        expect(tracks.map((track) => track.playlistIndex), [0, 1, 2, 3]);
        expect(requests, hasLength(3));
      });

      test('$entry checks split tracklist evidence across overlapping ranks',
          () async {
        const list = 'Tracklist:\n0:00 Paper Lantern\n0:45 Glass River';
        const movements = 'Tracklist:\n0:00 I. Allegro\n0:45 II. Adagio';
        Map<String, Object?> unmeasured(int rank, String description,
                {int? id, int? seconds}) =>
            {
              ...rankedSong(rank, id: _discoveryId(id ?? rank)),
              'lengthSeconds': seconds,
              'description': description,
            };

        respond = (request) async {
          final rows = switch (requestedPage(request)) {
            '1' => [
                unmeasured(0, list),
                rankedSong(1),
                unmeasured(2, movements),
                unmeasured(3, ''),
                unmeasured(4, list, id: 3, seconds: 0),
              ],
            '2' => [
                rankedSong(0),
                unmeasured(5, list, id: 1),
                rankedSong(2),
                rankedSong(3),
                rankedSong(6),
              ],
            _ => throw StateError('Unexpected extra chart request.'),
          };
          return _json(chart(rows, count: 7), request);
        };
        final tracks = await load();
        expect(tracks.map((song) => song.playlistIndex), [2, 6]);
        expect(tracks.first.durationSeconds, 212);
        expect(requests, hasLength(2));
      });

      test('$entry checks missing evidence against the final ranked duration',
          () async {
        Map<String, Object?> copy(int rank, int id, int seconds) => {
              ...rankedSong(rank, id: _discoveryId(id)),
              'lengthSeconds': seconds,
              if (seconds == 0)
                'description':
                    'Tracklist:\n0:00 Paper Lantern\n0:45 Glass River',
            };
        respond = (request) async {
          final rows = switch (requestedPage(request)) {
            '1' => [copy(2, 0, 0), copy(3, 1, 0)],
            '2' => [copy(4, 0, 30), copy(5, 1, 123)],
            '3' => [copy(0, 0, 123), copy(1, 1, 30)],
            _ => throw StateError('Unexpected extra chart request.'),
          };
          return _json(chart(rows, count: 6), request);
        };
        final tracks = await load();
        expect(tracks.map((song) => song.playlistIndex), [1]);
        expect(tracks.single.durationSeconds, 30);
        expect(requests, hasLength(3));
      });

      test('$entry restores a missing duration from an overlapping page only',
          () async {
        respond = (request) async {
          final rows = switch (requestedPage(request)) {
            '1' => [
                {...rankedSong(0), 'lengthSeconds': null},
                rankedSong(1),
              ],
            '2' => [
                {...rankedSong(0), 'title': 'Duplicate', 'lengthSeconds': 123},
                rankedSong(2),
              ],
            _ => throw StateError('Unexpected extra chart request.'),
          };
          return _json(chart(rows, count: 3), request);
        };
        final tracks = await load();
        expect(tracks.map((track) => track.playlistIndex), [0, 1, 2]);
        expect(tracks.first.title, 'Rank 1');
        expect(tracks.first.durationSeconds, 123);
        expect(tracks.first.watchSource?.resolve(db), musicPrimary);
        expect(requests, hasLength(2));
      });
    }

    for (final warm in [false, true]) {
      final state = warm ? 'warm' : 'cold';
      test('mixed durations preserve a $state chart cache', () async {
        final cache = chartCache();
        const cached =
            MusicTrack(videoId: _songId, title: 'Cached song', isListed: true);
        if (warm) {
          await cache.writeChart(chartId, [cached], isCurrent: () => true);
        }
        respond = (request) async {
          expect(requestedPage(request), '1');
          return _json(
              chart([
                rankedSong(0),
                {...rankedSong(1), 'lengthSeconds': 0},
                rankedSong(2),
              ], count: 3),
              request);
        };
        final snapshots = <MusicCollection>[];
        await expectLater(
            catalog.getPublicPlaylistProgressively(chartId,
                isCurrent: () => true, onProgress: snapshots.add),
            throwsA(isA<MusicChartIncomplete>().having(
                (error) => error.tracks.map((track) => track.playlistIndex),
                'available source ranks',
                [0, 2])));
        expect(snapshots.single.loadingComplete, isFalse);
        expect(snapshots.single.isCachedSnapshot, warm);
        expect(
            snapshots.single.catalogAccount?.accountId, musicPrimary.accountId);
        if (warm) {
          expect(snapshots.single.tracks.single.videoId, cached.videoId);
          expect(cache.readChart(chartId)!.single.videoId, cached.videoId);
        } else {
          expect(snapshots.single.tracks.map((track) => track.playlistIndex),
              [0, 2]);
          expect(snapshots.single.videoCount, 3);
          expect(cache.readChart(chartId), isNull);
        }
        expect(requests, hasLength(1));
      });
    }

    for (final removeBoth in [false, true]) {
      test('repeated chart evidence revises the preview (empty=$removeBoth)',
          () async {
        respond = (request) async {
          final repeated = requestedPage(request) == '2';
          return _json(
              chart([
                for (final rank in [0, 1])
                  {
                    ...rankedSong(rank),
                    if (repeated && (rank == 0 || removeBoth)) ...{
                      'lengthSeconds': 0,
                      'description':
                          'Tracklist:\n0:00 Paper Lantern\n0:45 Glass River',
                    },
                  }
              ], count: 3),
              request);
        };
        final previews = <List<MusicTrack>>[];
        final remaining = [if (!removeBoth) 1];
        await expectLater(
            catalog.getChartSongs(chartId, onPartialResults: previews.add),
            throwsA(isA<MusicChartIncomplete>().having(
                (error) => error.tracks.map((song) => song.playlistIndex),
                'remaining ranks',
                remaining)));
        expect(previews.map((rows) => rows.map((song) => song.playlistIndex)), [
          [0, 1],
          remaining
        ]);
        expect(requests, hasLength(2));
      });
    }

    test('a repeated chart page cannot add rows or promote a repaired rank',
        () async {
      respond = (request) async {
        final first = requestedPage(request) == '1';
        return _json(
            chart([
              {...rankedSong(0), if (first) 'lengthSeconds': null},
              {...rankedSong(1), if (first) 'liveNow': true},
              rankedSong(2),
            ], count: 4),
            request);
      };
      final previews = <List<MusicTrack>>[];
      await expectLater(
          catalog.getChartSongs(chartId, onPartialResults: previews.add),
          throwsA(isA<MusicChartIncomplete>().having(
              (error) => error.tracks.single.playlistIndex, 'rank', 2)));
      expect(previews.single.single.playlistIndex, 2);
      expect(requests, hasLength(2));
    });

    for (final shorterFirst in [false, true]) {
      test(
          'best chart duration donor is independent of arrival order '
          '(shorter first=$shorterFirst)', () async {
        respond = (request) async {
          final shorter = {
            ...rankedSong(3, id: _discoveryId(0)),
            'lengthSeconds': 30
          };
          final longer = {
            ...rankedSong(1, id: _discoveryId(0)),
            'lengthSeconds': 123
          };
          final rows = switch (requestedPage(request)) {
            '1' => [
                {
                  ...rankedSong(0),
                  'lengthSeconds': null,
                  'description':
                      'Tracklist:\n0:00 Paper Lantern\n0:45 Glass River',
                },
                rankedSong(2),
              ],
            '2' => [shorterFirst ? shorter : longer],
            '3' => [shorterFirst ? longer : shorter],
            _ => throw StateError('Unexpected extra chart request.'),
          };
          return _json(chart(rows, count: 4), request);
        };
        final tracks = await catalog.getChartSongs(chartId);
        expect(tracks.map((track) => track.playlistIndex), [2]);
        expect(requests, hasLength(3));
      });
    }

    test('Discover receives validated chart songs before page two returns',
        () async {
      final next = Completer<http.Request>();
      final response = Completer<http.Response>();
      respond = (request) async {
        if (requestedPage(request) == '1') {
          return _json(
              chart([rankedSong(1), rankedSong(0)], count: 3), request);
        }
        next.complete(request);
        return response.future;
      };
      final previews = <List<MusicTrack>>[];
      final result =
          catalog.getChartSongs(chartId, onPartialResults: previews.add);
      final request = await next.future;
      expect(previews.single.map((track) => track.playlistIndex), [0, 1]);
      expect(previews.single.first.watchSource?.resolve(db), musicPrimary);
      response.complete(_json(chart([rankedSong(2)], count: 3), request));
      expect((await result).map((track) => track.playlistIndex), [0, 1, 2]);
    });

    test('chart resumes page two after playback without replaying page one',
        () async {
      final started = Completer<void>();
      final release = Completer<void>();
      respond = (request) async {
        if (requestedPage(request) == '1') {
          return _json(chart([rankedSong(0)], count: 2), request);
        }
        if (!started.isCompleted) {
          final detach = HttpRequestCancellation.current!.onCancel(
              () => release.completeError(const HttpRequestCancelled()));
          started.complete();
          try {
            await release.future;
          } finally {
            detach();
          }
        }
        return _json(chart([rankedSong(1)], count: 2), request);
      };
      final previews = <List<MusicTrack>>[];
      final result =
          catalog.getChartSongs(chartId, onPartialResults: previews.add);
      await started.future;
      final owner = Object();
      final startup = Object();
      MusicStartupPriority.begin(owner, startup);
      try {
        await Future<void>.delayed(Duration.zero);
        expect(release.isCompleted, isTrue);
        expect(requests.map(requestedPage), ['1', '2']);
      } finally {
        if (!release.isCompleted) release.complete();
        MusicStartupPriority.end(owner, startup);
      }
      expect((await result).map((track) => track.playlistIndex), [0, 1]);
      expect(requests.map(requestedPage), ['1', '2', '2']);
      expect(previews.single.single.playlistIndex, 0);
    });

    test('full chart presents the prefetched chart before refreshing',
        () async {
      final cachedId = _discoveryId(1);
      await chartCache().writeChart(chartId,
          [MusicTrack(videoId: cachedId, title: 'Cached song', isListed: true)],
          isCurrent: () => true);
      final snapshots = <MusicCollection>[];
      respond = (request) async {
        expect(requestedPage(request), '1');
        expect(snapshots.single.tracks.single.videoId, cachedId);
        expect(snapshots.single.loadingComplete, isFalse);
        return _json(chart([rankedSong(0)], count: 1), request);
      };

      final refreshed = await catalog.getPublicPlaylistProgressively(chartId,
          isCurrent: () => true, onProgress: snapshots.add);
      expect(refreshed.tracks.single.videoId, _discoveryId(0));
      expect(refreshed.loadingComplete, isTrue);
    });

    test('a successful empty full chart replaces its cached rows', () async {
      final cache = chartCache();
      const cached =
          MusicTrack(videoId: _songId, title: 'Cached song', isListed: true);
      await cache.writeChart(chartId, [cached], isCurrent: () => true);
      final cacheCleared = db
          .watchSetting(musicDiscoverCacheSettingName)
          .firstWhere((_) => cache.readChart(chartId) == null);
      respond = (request) async {
        expect(requestedPage(request), '1');
        return _json(chart([], count: 0), request);
      };

      final snapshots = <MusicCollection>[];
      final refreshed = await catalog.getPublicPlaylistProgressively(chartId,
          isCurrent: () => true, onProgress: snapshots.add);
      expect(snapshots.single.tracks.single.title, cached.title);
      expect(refreshed.loadingComplete, isTrue);
      expect(refreshed.tracks, isEmpty);
      await cacheCleared.timeout(const Duration(seconds: 3));
      expect(cache.readChart(chartId), isNull);
    });

    test('full chart presents page one before a later page returns HTTP 503',
        () async {
      final snapshots = <MusicCollection>[];
      final secondRequested = Completer<http.Request>();
      final secondPage = Completer<http.Response>();
      respond = (request) async {
        switch (requestedPage(request)) {
          case '1':
            return _json(
                chart([rankedSong(0), rankedSong(1)], count: 4), request);
          case '2':
            secondRequested.complete(request);
            return secondPage.future;
          default:
            throw StateError('Unexpected extra chart request.');
        }
      };

      final loading = expectLater(
          catalog.getPublicPlaylistProgressively(chartId,
              isCurrent: () => true, onProgress: snapshots.add),
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'status', 503)));
      final request = await secondRequested.future;
      expect(snapshots.single.tracks.map((track) => track.videoId),
          [0, 1].map(_discoveryId));
      expect(snapshots.single.loadingComplete, isFalse);
      secondPage.complete(http.Response('Unavailable', 503, request: request));
      await loading;
      expect(snapshots, hasLength(1));
      expect(requests, hasLength(2));
      expect(chartCache().readChart(chartId), isNull);
    });

    test('a failed chart refresh keeps the complete cached list', () async {
      final cache = chartCache();
      final cachedTracks = [
        for (var rank = 0; rank < 4; rank++)
          MusicTrack(
              videoId: _discoveryId(rank),
              title: 'Cached rank $rank',
              isListed: true),
      ];
      await cache.writeChart(chartId, cachedTracks, isCurrent: () => true);
      respond = (request) async {
        if (requestedPage(request) == '1') {
          return _json(
              chart([rankedSong(0), rankedSong(1)], count: 4), request);
        }
        return http.Response('Unavailable', 503, request: request);
      };
      final snapshots = <MusicCollection>[];
      await expectLater(
          catalog.getPublicPlaylistProgressively(chartId,
              isCurrent: () => true, onProgress: snapshots.add),
          throwsA(isA<InvidiousServiceError>()));
      final ids = cachedTracks.map((track) => track.videoId);
      expect(snapshots.single.tracks.map((track) => track.videoId), ids);
      expect(cache.readChart(chartId)!.map((track) => track.videoId), ids);
    });

    for (final mode in ['repeated', 'short', 'page limit']) {
      test('a $mode chart refresh preserves the complete cache', () async {
        final cache = chartCache();
        final cached = [
          for (var rank = 0; rank < 6; rank++)
            MusicTrack(
                videoId: _discoveryId(rank),
                title: 'Cached rank $rank',
                isListed: true),
        ];
        await cache.writeChart(chartId, cached, isCurrent: () => true);
        respond = (request) async {
          final page = int.parse(requestedPage(request)!);
          final rows = switch (mode) {
            'repeated' => [rankedSong(0)],
            'short' when page > 1 => <Object>[],
            _ => [rankedSong(page - 1)],
          };
          return _json(chart(rows, count: 6), request);
        };
        final snapshots = <MusicCollection>[];
        await expectLater(
            catalog.getPublicPlaylistProgressively(chartId,
                isCurrent: () => true, onProgress: snapshots.add),
            throwsA(isA<MusicChartIncomplete>().having(
                (error) => error.tracks.length,
                'available ranked rows',
                mode == 'page limit' ? 5 : 1)));

        expect(requests, hasLength(mode == 'page limit' ? 5 : 2));
        expect(snapshots.single.tracks.map((track) => track.title),
            cached.map((track) => track.title));
        expect(snapshots.single.loadingComplete, isFalse);
        expect(cache.readChart(chartId)!.map((track) => track.title),
            cached.map((track) => track.title));
      });
    }

    test('malformed source rows do not confirm an empty chart', () async {
      final cache = chartCache();
      const track =
          MusicTrack(videoId: _songId, title: 'Cached song', isListed: true);
      await cache.writeChart(chartId, [track], isCurrent: () => true);
      for (final payload in [
        chart([
          false,
          {'title': <String>[]}
        ], count: 2),
        chart([], count: -1),
        chart([rankedSong(0)], count: 0),
      ]) {
        respond = (request) async {
          expect(requestedPage(request), '1');
          return _json(payload, request);
        };
        final snapshots = <MusicCollection>[];
        await expectLater(
            catalog.getPublicPlaylistProgressively(chartId,
                isCurrent: () => true, onProgress: snapshots.add),
            throwsA(isA<FormatException>()));
        expect(snapshots.single.tracks.single.title, track.title);
        expect(cache.readChart(chartId)!.single.title, track.title);
      }
    });

    test('rejects a response that names a different playlist', () async {
      respond = (request) async {
        expect(requestedPage(request), '1');
        return _json(
            chart([rankedSong(0)], count: 1, id: _playlistId), request);
      };
      await expectLater(catalog.getChartSongs(chartId),
          throwsA(isA<MusicCatalogException>()));
      await expectLater(
          catalog.getPublicPlaylistProgressively(chartId,
              isCurrent: () => true, onProgress: (_) {}),
          throwsA(isA<MusicCatalogException>()));
    });

    test('does not display tracks from a chart marked private', () async {
      respond = (request) async {
        expect(requestedPage(request), '1');
        return _json(
            chart([rankedSong(0)], count: 1, isListed: false), request);
      };
      await expectLater(catalog.getChartSongs(chartId),
          throwsA(isA<MusicPlaylistAccessChanged>()));
      await expectLater(
          catalog.getPublicPlaylistProgressively(chartId,
              isCurrent: () => true,
              onProgress: (_) => fail('Published a private playlist.')),
          throwsA(isA<MusicPlaylistAccessChanged>()));
    });

    test('a private chart response retires only the matching cached chart',
        () async {
      final cache = chartCache();
      final otherId = musicCharts[1].playlistId;
      const track =
          MusicTrack(videoId: _songId, title: 'Cached song', isListed: true);
      await cache.writeChart(chartId, [track], isCurrent: () => true);
      await cache.writeChart(otherId, [track], isCurrent: () => true);
      respond = (request) async {
        expect(requestedPage(request), '1');
        return _json(
            chart([rankedSong(0)], count: 1, isListed: false), request);
      };
      final snapshots = <MusicCollection>[];
      await expectLater(
          catalog.getPublicPlaylistProgressively(chartId,
              isCurrent: () => true, onProgress: snapshots.add),
          throwsA(isA<MusicPlaylistAccessChanged>()));

      expect(snapshots.single.tracks.single.title, track.title);
      expect(cache.readChart(chartId), isNull);
      expect(cache.readChart(otherId)!.single.title, track.title);
    });

    test('a private response without videos survives a filter change',
        () async {
      final initialCache = chartCache();
      const track =
          MusicTrack(videoId: _songId, title: 'Cached song', isListed: true);
      await initialCache.writeChart(chartId, [track], isCurrent: () => true);
      final filter = VideoFilter(value: 'A different title');
      await db.saveFilter(filter);
      final changedCache = chartCache();
      await changedCache.writeChart(chartId, [track], isCurrent: () => true);
      await db.deleteFilter(filter);
      respond = (request) async {
        expect(requestedPage(request), '1');
        await db.saveFilter(filter);
        return _json({'playlistId': chartId, 'isListed': false}, request);
      };

      await expectLater(
          catalog.getPublicPlaylistProgressively(chartId,
              isCurrent: () => true, onProgress: (_) {}),
          throwsA(isA<MusicPlaylistAccessChanged>()));
      expect(initialCache.readChart(chartId), isNull);
      expect(changedCache.readChart(chartId), isNull);
    });
  });

  test(
      'Music entry points keep the saved primary after the current account changes',
      () async {
    await setMusicSource();
    await db.useServer(musicBackup);
    respond = (request) async {
      expect(request.url.origin, musicPrimary.url);
      expect(request.headers['x-activity-account'], 'music');
      if (request.url.path.endsWith('/$_channelId')) {
        return _json(_channel(), request);
      }
      if (request.url.path.endsWith('/$_songId')) {
        return _json({..._song(), 'genre': 'Music'}, request);
      }
      if (request.url.path.endsWith('/$_playlistId')) {
        return _json({..._playlist(count: 1), 'isListed': true}, request);
      }
      expect(request.url.path, '/api/v1/search');
      return _json([_song()], request);
    };

    final song = (await catalog.searchSongs('test track')).single;
    expect(song.toVideo().canRoutePublicly, isTrue);
    expect((await catalog.getArtistOverview(_channelId)).artist.id, _channelId);
    expect((await catalog.getDiscoverySongs()).single.videoId, _songId);
    final playlist = await catalog.getPublicPlaylistProgressively(_playlistId,
        onProgress: (_) {}, isCurrent: () => true);
    expect(playlist.catalogAccount?.accountId, musicPrimary.accountId);
    expect(requests.map((request) => request.url.path), [
      '/api/v1/search',
      '/api/v1/channels/$_channelId',
      '/api/v1/search',
      '/api/v1/videos/$_songId',
      '/api/v1/playlists/$_playlistId',
    ]);
    expect((await db.getCurrentlySelectedServer()).accountId,
        musicBackup.accountId);
  });

  test('Music search contacts a backup only when explicitly requested',
      () async {
    await setMusicSource();
    respond = (request) async {
      if (request.url.origin == musicPrimary.url) {
        return http.Response('Unavailable', 503,
            request: request, headers: {'content-type': 'text/plain'});
      }
      expect(request.url.origin, musicBackup.url);
      expect(request.headers['x-activity-account'], 'backup');
      return _json([_song()], request);
    };

    await expectLater(catalog.searchSongs('public query'),
        throwsA(isA<InvidiousServiceError>()));
    expect(requests.map((request) => request.url.origin), [musicPrimary.url]);
    final backup = (await catalog.publicSearchBackups()).single;
    expect(backup.accountId, musicBackup.accountId);
    final page = await catalog.searchPageOn(
        'public query', MusicCatalogSearchType.songs, 1, backup);
    expect(page.hits.single.id, _songId);
    expect(requests.map((request) => request.url.origin),
        [musicPrimary.url, musicBackup.url]);
    expect((await db.getCurrentlySelectedServer()).url,
        'https://invidious.example');
  });

  test('a preference edit retires late results and reads from the new source',
      () async {
    await setMusicSource();
    final sent = Completer<http.Request>();
    final response = Completer<http.Response>();
    respond = (request) async {
      if (request.url.origin == musicPrimary.url) {
        sent.complete(request);
        return response.future;
      }
      expect(request.url.origin, musicBackup.url);
      return _json([_song(id: 'aaaaaaaaaaa')], request);
    };

    final pending = catalog.searchSongs('same query');
    final rejected =
        expectLater(pending, throwsA(isA<MusicCatalogException>()));
    final first = await sent.future;
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.music,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(musicBackup)));
    response.complete(_json([_song()], first));
    await rejected;

    final current = await catalog.searchSongs('same query');
    expect(current.single.videoId, 'aaaaaaaaaaa');
    expect(requests.map((request) => request.url.origin),
        [musicPrimary.url, musicBackup.url]);
  });

  test('unknown link and playlist keep their source account', () async {
    await setMusicSource();
    respond = (request) async {
      expect(request.url.origin, 'https://invidious.example');
      expect(request.headers['x-activity-account'], isNull);
      return request.url.path.contains('/playlists/')
          ? _json({..._playlist(count: 1), 'isListed': false}, request)
          : _json(_song(), request);
    };

    final song = await catalog.getSong(_songId,
        loadObserver: VideoLoadObserver(isCurrent: () => true, onRetry: () {}));
    final collection = await catalog.getPlaylist(_playlistId);
    final source = await db.getCurrentlySelectedServer();
    expect(song.toVideo().watchSource?.resolve(db), source);
    expect(collection.tracks.single.toVideo().watchSource,
        WatchVideoAccount.fromServer(source));
    expect(requests, hasLength(2));
  });

  test('public Music playlist keeps verifiable origin only for unknown songs',
      () async {
    await setMusicSource();
    respond = (request) async {
      expect(request.url.origin, musicPrimary.url);
      return _json({
        ..._playlist(count: 5, songs: [
          {..._song(index: 7), 'indexId': 'unknown-copy'},
          {..._song(id: _discoveryId(1), index: 8), 'isListed': true},
          {..._song(id: _discoveryId(2), index: 9), 'isListed': false},
          {..._song(id: _discoveryId(3), index: 10), 'premium': true},
          {..._song(id: _discoveryId(4), index: 11), 'paid': true},
        ]),
        'isListed': true,
      }, request);
    };

    final playlist = await catalog.getPublicPlaylistProgressively(_playlistId,
        onProgress: (_) {}, isCurrent: () => true);
    final videos = playlist.tracks.map((track) => track.toVideo()).toList();
    final unknown = videos.first;
    final origin = WatchVideoAccount.fromServer(musicPrimary);
    expect(unknown.videoId, _songId);
    expect(unknown.index, 7);
    expect(unknown.indexId, 'unknown-copy');
    expect(unknown.canRoutePublicly, isFalse);
    expect(unknown.watchSource?.resolve(db), musicPrimary);
    expect(unknown.watchSource, isNot(origin));
    expect(unknown.watchSource?.asBound(), origin);
    expect(videos[1].canRoutePublicly, isTrue);
    for (final restricted in videos.skip(2)) {
      expect(restricted.isListed, isFalse);
      expect(restricted.watchSource, origin);
    }
    expect(requests, hasLength(1));
  });

  test('unknown Music playlist does not qualify unknown members', () async {
    await setMusicSource();
    respond = (request) async => _json(_playlist(count: 1), request);
    final origin = await db.getCurrentlySelectedServer();
    final playlist = await catalog.getPlaylist(_playlistId);
    expect(playlist.isListed, isNull);
    expect(playlist.tracks.single.toVideo().watchSource,
        WatchVideoAccount.fromServer(origin));
    expect(requests.single.url.origin, origin.url);
  });

  test(
      'Music Home keeps each saved song on its admitted metadata and audio route',
      () async {
    await setMusicSource();
    final current = await db.getCurrentlySelectedServer();
    final expected = {
      _discoveryId(1): musicPrimary,
      _discoveryId(2): musicBackup,
      _discoveryId(3): current,
    };
    final library = MusicLibraryService.forProfile(db, db.profileId);
    for (final id in expected.keys) {
      await library.save(MusicLibraryEntry(
          kind: MusicLibraryKind.song,
          id: id,
          title: 'Saved song',
          isListed: id == _discoveryId(1) ? true : null,
          watchSource: id == _discoveryId(2)
              ? WatchVideoAccount.fromServer(musicBackup)
              : null));
    }
    respond = (request) async {
      final id = request.url.pathSegments.last;
      expect(request.url.origin, expected[id]!.url);
      expect(request.headers['x-activity-account'],
          expected[id]!.customHeaders['x-activity-account']);
      return _json({
        ..._song(id: id),
        'adaptiveFormats': [
          {
            'type': 'audio/mp4',
            'itag': '140',
            'url': '${request.url.origin}/videoplayback?id=$id',
            'clen': '90',
            'lmt': '0',
            'projectionType': 'RECTANGULAR',
          },
        ],
      }, request);
    };

    final cards = RecommendationCandidates(db).localMusic();
    expect(cards.map((card) => card.videoId), unorderedEquals(expected.keys));
    expect(requests, isEmpty);
    for (final card in cards) {
      final song = await catalog.getSongForPlayback(card.toVideo(),
          loadObserver:
              VideoLoadObserver(isCurrent: () => true, onRetry: () {}));
      final video =
          song.playbackVideo!.preservingMusicMetadataFrom(song.toVideo());
      final plan = await resolveAudioPlaybackSources(
          video: video,
          offlineVideo: null,
          sessionId: 'music-home',
          isCurrent: () => true,
          skipDownload: true);
      final media = plan!.sources.single as ProgressiveAudioSource;
      expect(media.uri.origin, expected[card.videoId]!.url);
      expect(plan.playbackRoute!.server.accountId,
          expected[card.videoId]!.accountId);
    }
    expect(requests, hasLength(3));
  });

  test('mixed suggestion seeds use one authorized account per lookup',
      () async {
    await setMusicSource();
    final public = Video(videoId: _discoveryId(1), isListed: true);
    final bound = Video(
        videoId: _discoveryId(2),
        watchSource: WatchVideoAccount.fromServer(musicBackup));
    final legacy = Video(videoId: _discoveryId(3));
    respond = (request) async =>
        _json(_song(id: request.url.pathSegments.last), request);
    await catalog
        .getRelatedToSongs([bound, legacy, public], isCurrent: () => true);
    await catalog.getRelatedToSongs([bound, legacy], isCurrent: () => true);
    expect(requests.map((r) => (r.url.origin, r.url.pathSegments.last)), [
      (musicPrimary.url, public.videoId),
      (musicBackup.url, bound.videoId),
    ]);
  });

  test('Music only verifies the selected instance and preserves raw progress',
      () async {
    final first = _discoveryId(1);
    final second = _discoveryId(2);
    final third = _discoveryId(3);
    final fourth = _discoveryId(4);
    respond = (request) async {
      final url = request.url;
      expect(url.origin, 'https://invidious.example');
      if (url.path == '/api/v1/search') {
        expect(url.queryParameters['type'], 'video');
        return _json(
            url.queryParameters['page'] == '1'
                ? [_song(id: first), _song(id: second)]
                : [
                    {'type': 'video', 'videoId': third},
                    _song(id: fourth),
                    _song(id: third),
                  ],
            request);
      }
      return switch (url.pathSegments.last) {
        final id when id == first =>
          _json(_discoveryVideo(1, genre: 'Entertainment'), request),
        final id when id == second =>
          _json(_discoveryVideo(2, genre: null), request),
        final id when id == third => _json(_discoveryVideo(3), request),
        final id when id == fourth => _json(_discoveryVideo(7), request),
        _ => throw StateError('Unexpected request path: ${url.path}'),
      };
    };

    final broad =
        await catalog.searchPage('query', MusicCatalogSearchType.songs, 1);
    expect(broad.hits.map((hit) => hit.id), [first, second]);
    expect(requests, hasLength(1));

    final pageOne = await catalog.searchVerifiedSongsPage('query', 1);
    expect(pageOne.rawCount, 2);
    expect(pageOne.rawKeys, broad.rawKeys);
    expect(pageOne.hits, isEmpty);

    final pageTwo = await catalog.searchVerifiedSongsPage('query', 2);
    expect(pageTwo.rawCount, 3);
    expect(pageTwo.rawKeys, [
      MusicCatalogSearchHit.keyFor(MusicCatalogSearchType.songs, third),
      MusicCatalogSearchHit.keyFor(MusicCatalogSearchType.songs, fourth),
      MusicCatalogSearchHit.keyFor(MusicCatalogSearchType.songs, third),
    ]);
    expect(pageTwo.hits.map((hit) => hit.id), [third]);
    expect(requests.where((request) => request.url.path.endsWith('/$third')),
        hasLength(1));
  });

  test('Chart resolution verifies an unambiguous publisher and edition',
      () async {
    await setMusicSource();
    final exact = _discoveryId(1);
    final impostor = _discoveryId(2);
    final alternate = _discoveryId(3);
    const official = 'Wham! - Last Christmas (Official Music Video)';
    respond = (request) async {
      expect(request.url.origin, musicPrimary.url);
      final id = request.url.pathSegments.last;
      if (id == 'search') {
        return _json([
          {
            ..._musicVideo(exact, title: official, author: 'WHAM!'),
            'authorVerified': true
          },
          {
            ..._musicVideo(impostor, title: official, author: 'WHAM!'),
            'authorId': 'UC0987654321098765432109'
          },
          _musicVideo(alternate,
              author: 'WHAM!',
              title: 'Wham! - Last Christmas (Live) (Official Music Video)'),
        ], request);
      }
      return _json({
        ..._musicVideo(id, title: official, author: 'WhamVEVO'),
        if (id == impostor) 'authorId': 'UC0987654321098765432109',
        'genre': '',
      }, request);
    };

    final verified = await resolveRankedMusicChartEntry(
        const MusicChartEntry(
            title: 'Last Christmas',
            artist: 'Wham!',
            durationSeconds: 213,
            rank: 1),
        database: db,
        profileId: db.profileId,
        catalog: catalog,
        isCurrent: () => true);
    expect(verified?.videoId, exact);
    expect(requests.map((request) => request.url.pathSegments.last),
        ['search', exact, impostor]);
  });

  for (final serial in [false, true]) {
    test(
        'Music-only prioritizes an exact song past a failed row (serial: $serial)',
        () async {
      if (serial) {
        await NetworkProxy.instance
            .initialize(saved: '{"enabled":true}', configureNative: false);
      }
      final ids = List.generate(8, _discoveryId);
      final exact = _musicVideo(ids.last,
          title: 'Test artist – Blue Lantern (Official Audio)');
      final previews = <MusicCatalogSearchPage>[];
      final recovery = Completer<void>();
      respond = (request) async {
        final id = request.url.pathSegments.last;
        if (id == 'search') {
          return _json([
            for (var i = 0; i < 6; i++) _discoveryVideo(i),
            {...exact, 'videoId': ids[6], 'liveNow': true},
            exact,
            exact,
          ], request);
        }
        if (id == ids.first) {
          return http.Response('{"error":"Extractor failure"}', 500,
              request: request, headers: {'content-type': 'application/json'});
        }
        if (id == ids[1]) recovery.complete();
        if (id == ids.last && !serial) {
          await recovery.future.timeout(const Duration(seconds: 5));
        }
        return _json(
            id == ids.last ? exact : _discoveryVideo(ids.indexOf(id)), request);
      };

      await expectLater(
          catalog.searchPageProgressively(
              'Blue Lantern', MusicCatalogSearchType.songs, 1,
              verifySongs: true, onProgress: previews.add),
          throwsA(isA<InvidiousServiceError>().having(
              (error) => error.errorCode, 'error', 'Extractor failure')));
      expect(requests.map((request) => request.url.pathSegments.last),
          ['search', ids.last, ...ids.take(3)]);
      expect(
          previews.last.hits.map((hit) => hit.id), [ids[1], ids[2], ids.last]);
      expect(previews.last.rawKeys, [
        for (final id in [...ids, ids.last]) 'songs:$id'
      ]);
    });
  }

  for (final query in [
    "deja vu — don't stay",
    "Don't Stay by Déjà Vu",
    "don't stay deja vu"
  ]) {
    test('Music-only prioritizes exact credits in wire order for $query',
        () async {
      await NetworkProxy.instance
          .initialize(saved: '{"enabled":true}', configureNative: false);
      final ids = List.generate(7, _discoveryId);
      final previews = <MusicCatalogSearchPage>[];
      respond = (request) async {
        final id = request.url.pathSegments.last;
        if (id == 'search') {
          expect(request.url.queryParameters['q'], query);
          Map<String, Object?> topic(int i) => _musicVideo(ids[i],
              title: 'Don’t Stay', author: 'Déjà Vu - Topic');
          return _json([
            {...topic(0), 'title': 'Don’t Stay (Live)'},
            {...topic(1), 'author': 'Another artist - Topic'},
            topic(2),
            {...topic(3), 'isListed': false},
            {...topic(4), 'author': 42},
            _musicVideo(ids[5],
                title: 'Déjà Vu - Don’t Stay (Official Audio)',
                author: 'Déjà Vu'),
            topic(6),
          ], request);
        }
        return _json(
            _discoveryVideo(ids.indexOf(id),
                genre: id == ids.last ? 'Entertainment' : 'Music'),
            request);
      };

      final page = await catalog.searchPageProgressively(
          query, MusicCatalogSearchType.songs, 1,
          verifySongs: true, onProgress: previews.add);
      expect(requests.skip(1).map((request) => request.url.pathSegments.last),
          [ids[2], ids[5], ids[6], ids[0], ids[1], ids[4]]);
      expect(previews[1].hits.map((hit) => hit.id), [ids[2], ids[5]]);
      expect(page.hits.map((hit) => hit.id),
          [ids[0], ids[1], ids[2], ids[4], ids[5]]);
      expect(page.rawKeys, [for (final id in ids) 'songs:$id']);
    });
  }

  for (final (query, title, brokenRow) in [
    ('Vouge', 'VOGUE', true),
    ('Bohemien Rapsody', 'Bohemian Rhapsody', false),
  ]) {
    test('Music-only prioritizes typo matches after exact hits for $query',
        () async {
      await NetworkProxy.instance
          .initialize(saved: '{"enabled":true}', configureNative: false);
      final ids = List.generate(9, _discoveryId);
      final near =
          _musicVideo(ids[7], title: 'Test artist – $title (Official Audio)');
      final rows = [
        for (var i = 0; i < 5; i++) _discoveryVideo(i),
        {...near, 'videoId': ids[5], 'liveNow': true},
        {...near, 'videoId': ids[6]},
        near,
        _musicVideo(ids[8], title: query),
        near,
      ];
      final previews = <MusicCatalogSearchPage>[];
      respond = (request) async {
        final id = request.url.pathSegments.last;
        if (id == 'search') {
          expect(request.url.queryParameters['q'], query);
          return _json(rows, request);
        }
        if (brokenRow && id == ids.first) {
          return http.Response('{"error":"Extractor failure"}', 500,
              request: request, headers: {'content-type': 'application/json'});
        }
        return _json({
          ...rows[ids.indexOf(id)],
          if (id == ids[6]) 'genre': 'Entertainment',
        }, request);
      };

      final result = catalog.searchPageProgressively(
          query, MusicCatalogSearchType.songs, 1,
          verifySongs: true, onProgress: previews.add);
      final expectedHits = [
        if (brokenRow) ...ids.skip(1).take(2) else ...ids.take(5),
        ids[7],
        ids[8],
      ];
      if (brokenRow) {
        await expectLater(
            result,
            throwsA(isA<InvidiousServiceError>().having(
                (error) => error.errorCode, 'error', 'Extractor failure')));
      } else {
        final page = await result;
        expect(page.hits.map((hit) => hit.id), expectedHits);
      }
      expect(requests.map((request) => request.url.pathSegments.last),
          ['search', ids[8], ids[6], ids[7], ...ids.take(brokenRow ? 3 : 5)]);
      expect(previews.first.hits.single.id, ids[8]);
      expect(previews[1].hits.map((hit) => hit.id), [ids[7], ids[8]]);
      expect(previews.last.hits.map((hit) => hit.id), expectedHits);
      for (final preview in previews) {
        expect(preview.rawCount, rows.length);
        expect(preview.rawKeys, [
          for (final id in [...ids, ids[7]]) 'songs:$id'
        ]);
      }
    });
  }

  test(
      'spelling retry checks a single batch of relevant songs and only admits Music',
      () async {
    final ids = List.generate(6, _discoveryId);
    final rows = [
      _discoveryVideo(0),
      {..._musicVideo(ids[1], title: 'Vogue'), 'liveNow': true},
      _musicVideo(ids[2], title: 'Vogue'),
      _musicVideo(ids[3], title: 'Vogue'),
      _musicVideo(ids[4], title: 'Vogue'),
      _musicVideo(ids[5], title: 'Vogue'),
    ];
    respond = (request) async {
      final id = request.url.pathSegments.last;
      if (id == 'search') {
        expect(request.url.queryParameters['q'], 'vogue');
        return _json(rows, request);
      }
      return _json({
        ...rows[ids.indexOf(id)],
        'genre': id == ids[2] ? 'Entertainment' : 'Music'
      }, request);
    };
    final previews = <MusicCatalogSearchPage>[];
    final result = await catalog.searchSuggestedSongs('vogue',
        isCurrent: () => true, onProgress: previews.add);
    expect(requests.map((request) => request.url.pathSegments.last),
        ['search', ids[2], ids[3]]);
    expect(result.hits.single.id, ids[3]);
    expect(previews.last.hits.single.id, ids[3]);
    expect(result.rawCount, rows.length);
  });

  test('Music-only previews show ready songs past a slow verification',
      () async {
    final ids = List.generate(3, (index) => _discoveryId(index + 1));
    final fourth = _discoveryId(4);
    final secondStarted = Completer<void>();
    final thirdStarted = Completer<void>();
    final fourthStarted = Completer<void>();
    final releaseSecond = Completer<void>();
    final previews = <MusicCatalogSearchPage>[];
    var active = 0;
    var peak = 0;
    respond = (request) async {
      final id = request.url.pathSegments.last;
      if (id == 'search') {
        return _json([
          for (final id in [...ids, fourth]) _song(id: id),
          _song(id: ids.first),
        ], request);
      }
      active++;
      if (active > peak) peak = active;
      try {
        if (id == ids[1]) {
          secondStarted.complete();
          await releaseSecond.future;
          return _json(_discoveryVideo(2, genre: 'Entertainment'), request);
        }
        if (id == ids[2]) thirdStarted.complete();
        if (id == fourth) fourthStarted.complete();
        return _json(
            _discoveryVideo(id == fourth ? 4 : ids.indexOf(id) + 1), request);
      } finally {
        active--;
      }
    };

    final result = catalog.searchPageProgressively(
        'query', MusicCatalogSearchType.songs, 1,
        verifySongs: true, onProgress: previews.add);
    final checked = expectLater(
        result,
        completion(isA<MusicCatalogSearchPage>().having(
            (page) => page.hits.map((hit) => hit.id),
            'ordered songs',
            [ids.first, ids.last, fourth])));
    try {
      await secondStarted.future.timeout(const Duration(seconds: 5));
      await thirdStarted.future.timeout(const Duration(seconds: 5));
      await fourthStarted.future.timeout(const Duration(seconds: 5));
      expect(peak, 2);
      final first = previews.first;
      expect(first.hits.map((hit) => hit.id), [ids.first]);
      expect(previews.last.hits.map((hit) => hit.id),
          containsAllInOrder([ids.first, ids.last]));
      expect(first.rawCount, 5);
      expect(first.rawKeys, [
        for (final id in [...ids, fourth, ids.first]) 'songs:$id'
      ]);
      expect(() => first.hits.clear(), throwsUnsupportedError);
      expect(() => first.rawKeys.clear(), throwsUnsupportedError);
    } finally {
      releaseSecond.complete();
    }
    await checked;
    expect(
        previews.last.hits.map((hit) => hit.id), [ids.first, ids.last, fourth]);
  });

  for (final failureFirst in [true, false]) {
    test(
        'Music-only keeps a verified peer when a row fails '
        '${failureFirst ? 'first' : 'last'} and reports an incomplete page',
        () async {
      final ids = List.generate(failureFirst ? 7 : 2, _discoveryId);
      final pending = Completer<void>();
      final release = Completer<void>();
      final recoveryStarted = Completer<void>();
      final previews = <MusicCatalogSearchPage>[];
      respond = (request) async {
        final id = request.url.pathSegments.last;
        if (id == 'search') {
          return _json([for (final id in ids) _song(id: id)], request);
        }
        if (id == ids[failureFirst ? 1 : 0]) {
          pending.complete();
          await release.future;
        } else {
          await pending.future;
        }
        if (failureFirst && id == ids[2]) recoveryStarted.complete();
        if (id == ids.first) {
          return http.Response('{"error":"Extractor failure"}', 500,
              request: request, headers: {'content-type': 'application/json'});
        }
        return _json(_discoveryVideo(ids.indexOf(id)), request);
      };
      final result = catalog.searchPageProgressively(
          'query', MusicCatalogSearchType.songs, 1,
          verifySongs: true, onProgress: previews.add);
      final checked = expectLater(
          result,
          throwsA(isA<InvidiousServiceError>().having(
              (error) => error.errorCode, 'error', 'Extractor failure')));
      await pending.future.timeout(const Duration(seconds: 5));
      if (failureFirst) {
        await recoveryStarted.future.timeout(const Duration(seconds: 5));
      }
      release.complete();
      await checked;
      final verified = failureFirst ? ids.sublist(1, 4) : [ids[1]];
      expect(previews.last.hits.map((hit) => hit.id), verified);
      expect(requests.map((request) => request.url.pathSegments.last),
          unorderedEquals(['search', ids.first, ...verified]));
    });
  }

  testWidgets('Music-only bounds recovery while both workers are stalled',
      (tester) async {
    final ids = List.generate(5, _discoveryId);
    final failRow = Completer<void>();
    final release = Completer<void>();
    final previews = <MusicCatalogSearchPage>[];
    respond = (request) async {
      final id = request.url.pathSegments.last;
      if (id == 'search') {
        return _json([for (final id in ids) _song(id: id)], request);
      }
      if (id == ids[1]) {
        await failRow.future;
        return http.Response('{"error":"Extractor failure"}', 500,
            request: request, headers: {'content-type': 'application/json'});
      }
      if (id != ids.first) await release.future;
      return _json(_discoveryVideo(ids.indexOf(id)), request);
    };
    Object? failure;
    final result = catalog
        .searchPageProgressively('query', MusicCatalogSearchType.songs, 1,
            verifySongs: true, onProgress: previews.add)
        .then<void>((_) => fail('Expected an incomplete page'),
            onError: (Object error) {
      failure = error;
    });
    try {
      await tester.pump();
      expect(previews.single.hits.single.id, ids.first);
      expect(requests, hasLength(4));
      failRow.complete();
      await tester.pump();
      expect(requests, hasLength(5));
      await tester.pump(const Duration(milliseconds: 649));
      expect(failure, isNull);
      await tester.pump(const Duration(milliseconds: 1));
      expect(
          failure,
          isA<InvidiousServiceError>().having(
              (error) => error.errorCode, 'error', 'Extractor failure'));
    } finally {
      if (!failRow.isCompleted) failRow.complete();
      release.complete();
      // Expire the first song's prepared metadata on the test clock.
      await tester.pump(const Duration(seconds: 30));
    }
    await result;
    expect(previews.single.hits.single.id, ids.first);
    expect(requests.map((request) => request.url.pathSegments.last),
        unorderedEquals(['search', ...ids.take(4)]));
  });

  test('Music-only stops recovery after a second item fails', () async {
    final ids = List.generate(6, _discoveryId);
    final releasePeer = Completer<void>();
    final secondFailure = Completer<void>();
    final previews = <MusicCatalogSearchPage>[];
    respond = (request) async {
      final id = request.url.pathSegments.last;
      if (id == 'search') {
        return _json([for (final id in ids) _song(id: id)], request);
      }
      if (id == ids[1]) {
        await releasePeer.future;
        return _json(_discoveryVideo(1), request);
      }
      if (id == ids[2]) secondFailure.complete();
      return http.Response('{"error":"Extractor failure"}', 500,
          request: request, headers: {'content-type': 'application/json'});
    };
    final result = catalog.searchPageProgressively(
        'query', MusicCatalogSearchType.songs, 1,
        verifySongs: true, onProgress: previews.add);
    final checked = expectLater(result, throwsA(isA<InvidiousServiceError>()));
    try {
      await secondFailure.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);
    } finally {
      releasePeer.complete();
    }
    await checked;
    expect(previews.single.hits.single.id, ids[1]);
    expect(requests.map((request) => request.url.pathSegments.last),
        unorderedEquals(['search', ...ids.take(3)]));
  });

  test('retiring a Music-only page stops publication and further checks',
      () async {
    final ids = List.generate(3, _discoveryId);
    final initial = Completer<void>();
    final release = Completer<void>();
    final previews = <MusicCatalogSearchPage>[];
    var current = true;
    var detailRequests = 0;
    respond = (request) async {
      final id = request.url.pathSegments.last;
      if (id == 'search') {
        return _json([for (final id in ids) _song(id: id)], request);
      }
      if (++detailRequests == 2) initial.complete();
      await release.future;
      return _json(_discoveryVideo(ids.indexOf(id)), request);
    };

    final result = catalog.searchPageProgressively(
        'query', MusicCatalogSearchType.songs, 1,
        verifySongs: true, isCurrent: () => current, onProgress: previews.add);
    final checked = expectLater(result, throwsStateError);
    try {
      await initial.future.timeout(const Duration(seconds: 5));
      current = false;
    } finally {
      release.complete();
    }
    await checked;
    expect(previews, isEmpty);
    expect(detailRequests, 2);
  });

  for (final rateLimited in [false, true]) {
    test('All previews songs before artist verification (limit: $rateLimited)',
        () async {
      await setMusicSource();
      final channelStarted = Completer<void>();
      final release = Completer<void>();
      final previews = <MusicCatalogSearchPage>[];
      respond = (request) async {
        expect(request.url.origin, musicBackup.url);
        expect(request.headers['x-activity-account'], 'backup');
        if (request.url.pathSegments.last == 'search') {
          return _json([_channel(), _song()], request);
        }
        channelStarted.complete();
        await release.future;
        return rateLimited
            ? http.Response('{"error":"Retry later"}', 429,
                request: request,
                headers: {
                    'content-type': 'application/json',
                    'retry-after': '30',
                  })
            : _json(_channel(), request);
      };

      final result = catalog.searchPageProgressively(
          'query', MusicCatalogSearchType.all, 1,
          backup: musicBackup,
          onProgress: previews.add,
          onCached: (_, __) => fail('A backup cannot preview cached results.'));
      final checked = expectLater(
          result,
          rateLimited
              ? throwsA(isA<InvidiousServiceError>())
              : completion(isA<MusicCatalogSearchPage>().having(
                  (page) => page.hits.map((hit) => hit.key),
                  'provider order',
                  ['artists:$_channelId', 'songs:$_songId'])));
      try {
        await channelStarted.future.timeout(const Duration(seconds: 5));
        expect(previews.single.hits.map((hit) => hit.key), ['songs:$_songId']);
        expect(
            previews.single.rawKeys, ['artists:$_channelId', 'songs:$_songId']);
      } finally {
        release.complete();
      }
      await checked;
      expect(previews.length, rateLimited ? 1 : 2);
    });
  }

  test('Music only rejects a detail redirect away from the selected instance',
      () async {
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json([_song()], request);
      }
      return http.Response('', 302, request: request, headers: {
        'location': 'https://www.youtube.com/watch?v=$_songId',
      });
    };

    await expectLater(catalog.searchVerifiedSongsPage('query', 1),
        throwsA(isA<http.ClientException>()));
    expect(requests.map((request) => request.url.origin),
        everyElement('https://invidious.example'));
    expect(requests.map((request) => request.url.path),
        ['/api/v1/search', '/api/v1/videos/$_songId']);
  });

  test('Music only propagates a rate limit and stops scheduling batch lookups',
      () async {
    final ids = List.generate(4, _discoveryId);
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json(ids.map((id) => _song(id: id)).toList(), request);
      }
      if (request.url.path.endsWith('/${ids.first}')) {
        return http.Response('{"error":"Slow down."}', 429,
            request: request,
            headers: {
              'content-type': 'application/json',
              'retry-after': '3600',
            });
      }
      return _json(_discoveryVideo(1), request);
    };

    await expectLater(catalog.searchVerifiedSongsPage('query', 1),
        throwsA(isA<InvidiousServiceError>()));
    expect(
        requests.where(
            (request) => ids.skip(2).contains(request.url.pathSegments.last)),
        isEmpty);
  });

  test('the production catalog defaults to Invidious', () {
    expect(musicCatalogService, isA<InvidiousMusicCatalogService>());
  });

  group('alternate Music upload preparation', () {
    final alternate = _discoveryId(1);
    const origin = 'https://invidious.example';

    Map<String, Object?> candidate(
      String id, {
      String channel = _channelId,
      String host = origin,
      String audioType = 'audio/mp4',
      List<String> trackIds = const [],
    }) =>
        {
          ..._musicVideo(
            id,
            authorId: channel,
            title: 'Test artist - Test song (Official Audio)',
          ),
          'adaptiveFormats': [
            for (final trackId in trackIds.isEmpty ? [null] : trackIds)
              {
                'type': audioType,
                'itag': '140',
                'url': '$host/videoplayback?id=$id',
                'clen': '90',
                'lmt': '0',
                'projectionType': 'RECTANGULAR',
                if (trackId != null)
                  'audioTrack': {
                    'id': trackId,
                    'audioIsDefault': trackId == 'en'
                  },
              },
          ],
        };

    test(
        'Similar radio songs require consent, public seeds and a current playable exact recording',
        () async {
      final original = (await _playingSong()).copyWith(isListed: true);
      final server = await db.getCurrentlySelectedServer();
      final similarId = _discoveryId(20);
      final excluded = _discoveryId(21);
      final rejected = _discoveryId(22);
      final undecodable = _discoveryId(23);
      final delayed = _discoveryId(24);
      final external = <http.Request>[];
      catalog = InvidiousMusicCatalogService(
          api: Service(httpClient: client),
          similarity: MusicSimilarityProvider(
              createClient: () => MockClient((request) async {
                    external.add(request);
                    final search = request.method == 'GET';
                    return _json(
                        search
                            ? [
                                {
                                  'recording_name': 'Test song',
                                  'recording_mbid': 'seed',
                                  'artist_credit_name': 'Test artist'
                                }
                              ]
                            : [
                                for (final by in [
                                  'Known',
                                  'Blocked',
                                  'First artist',
                                  'New artist'
                                ])
                                  {
                                    'recording_name': 'Other song',
                                    'recording_mbid': by,
                                    'artist_credit_name': by
                                  }
                              ],
                        request);
                  })));
      Map<String, Object?> recording(String id, String artist) => {
            ...candidate(id),
            'title': 'Other song',
            'author': '$artist - Topic',
            'isListed': true,
            'description': 'Provided to YouTube by Distributor\n\n'
                'Other song · $artist\n\nAlbum\n\n℗ 2020 Example\n\nAuto-generated by YouTube.'
          };
      final recordings = {
        for (final item in [
          (excluded, 'New artist'),
          (rejected, 'Other artist'),
          (undecodable, 'New artist'),
          (similarId, 'New artist')
        ])
          item.$1: recording(item.$1, item.$2)
      };
      final details = <String>[];
      respond = (request) async {
        if (request.url.path.endsWith('/search')) {
          if (request.url.queryParameters['q'] == 'First artist Other song') {
            return _json([recording(delayed, 'First artist')], request);
          }
          expect(request.url.queryParameters['q'], 'New artist Other song');
          return _json(recordings.values.toList(), request);
        }
        details.add(request.url.pathSegments.last);
        return _json(
            request.url.pathSegments.last == delayed
                ? recording(delayed, 'First artist')
                : recordings[request.url.pathSegments.last]!,
            request);
      };
      final openings = <String>[];
      final releaseFirst = Completer<bool>();
      final partial = Completer<List<Video>>();
      MusicRecommendationPlayability.installForTesting(db,
          primary: server,
          respectStartupPriority: false,
          preflight: (video, route, current) async => true,
          decodedPreflight: (video, route, current) async {
            openings.add(video.videoId);
            if (video.videoId == delayed) return releaseFirst.future;
            return video.videoId != undecodable;
          });
      Future<List<Video>> lookup(Video seed) =>
          catalog.findSimilarRadioSongs(seed,
              known: [
                original.copyWith(
                    musicMetadata: const MusicMetadata(
                        artist: 'Known', title: 'Other song'))
              ],
              hiddenArtists: {'Blocked'},
              excludeVideoIds: {excluded},
              onPartialResults: (songs) {
                if (!partial.isCompleted) partial.complete(songs);
              },
              isCurrent: () => true);
      expect(await lookup(original), isEmpty);
      await MusicSimilarRadioPreferences.setEnabled(db, true);
      expect(await lookup(original.copyWith(isListed: false)), isEmpty);
      expect(await lookup(original.copyWith(isListed: null)), isEmpty);
      expect(external, isEmpty);
      expect(requests, isEmpty);
      final finding = lookup(original);
      try {
        expect(
            (await partial.future.timeout(const Duration(seconds: 5)))
                .map((v) => v.videoId),
            [similarId]);
      } finally {
        releaseFirst.complete(true);
      }
      final songs = await finding;
      expect(songs.map((video) => video.videoId), [delayed, similarId]);
      expect(songs.last.playbackConnection?.server.url, server.url);
      expect(openings.where((id) => id != delayed), [undecodable, similarId]);
      expect(details, isNot(contains(excluded)));
      expect(external, hasLength(2));
    });

    test(
        'Other versions shows playable performers while an earlier opening is pending',
        () async {
      final original = (await _playingSong()).copyWith(isListed: true);
      final server = await db.getCurrentlySelectedServer();
      final first = _discoveryId(1);
      final cover = _discoveryId(2);
      final broken = _discoveryId(3);
      final unrelated = _discoveryId(4);
      final otherChannel = 'UC9999999999999999999999';
      Map<String, Object?> performance(String id, String artist,
              {String title = 'Test song'}) =>
          {
            ...candidate(id, channel: otherChannel),
            'title': title,
            'author': '$artist - Topic',
            'isListed': true,
            'description': 'Provided to YouTube by Example Distributor\n\n'
                '$title · $artist\n\nStudio Album\n\n℗ 2020 Example\n\nAuto-generated by YouTube.',
          };
      final rows = {
        first: {...candidate(first), 'isListed': true},
        cover: performance(cover, 'Second Performer'),
        broken: performance(broken, 'Third Performer'),
        unrelated: performance(unrelated, 'Fourth Performer',
            title: 'Entirely different song'),
      };
      final requestsForDetails = <String>[];
      respond = (req) async {
        expect(req.url.origin, server.url);
        if (req.url.path.endsWith('/search')) {
          return _json([_song(), ...rows.values], req);
        }
        final id = req.url.pathSegments.last;
        requestsForDetails.add(id);
        return _json(rows[id]!, req);
      };
      final releaseFirst = Completer<bool?>();
      final otherReady = Completer<void>();
      final checkedIds = <String>[];
      MusicRecommendationPlayability.installForTesting(db,
          primary: server, respectStartupPriority: false,
          preflight: (item, admitted, current) async {
        expect(admitted.url, server.url);
        checkedIds.add(item.videoId);
        return item.videoId == first
            ? await releaseFirst.future
            : item.videoId != broken;
      });
      final snapshots = <List<String>>[];
      final result = catalog.findMusicVersions(original,
          isCurrent: () => true,
          onPartialResults: (items) {
            final ids = items.map((item) => item.videoId).toList();
            snapshots.add(ids);
            if (ids.contains(cover) && !otherReady.isCompleted) {
              otherReady.complete();
            }
          });
      try {
        await otherReady.future.timeout(const Duration(seconds: 4));
        expect(snapshots.last, contains(cover));
        expect(snapshots.last, isNot(contains(first)));
      } finally {
        releaseFirst.complete(true);
      }
      final versions = await result;
      expect(versions.map((item) => item.videoId), [first, cover]);
      final alternateArtist = versions.last;
      expect(alternateArtist.musicMetadata?.artist, 'Second Performer');
      expect(alternateArtist.playbackConnection?.server.url, server.url);
      expect(checkedIds, unorderedEquals([first, cover, broken]));
      expect(requestsForDetails, unorderedEquals([first, cover, broken]));
    });

    test('Other versions probes only the admitted combined fallback', () async {
      mockMediaCompanionTransport();
      const companion = 'https://companion.example';
      final server = await db.setMediaCompanionOrigin(
          await db.getCurrentlySelectedServer(), companion,
          enabled: true);
      final original = (await _playingSong()).copyWith(isListed: true);
      final blocked = _discoveryId(3);
      final combined = _discoveryId(4);
      final path = '/videoplayback?id=$combined';
      final rows = {
        blocked: candidate(blocked, host: companion),
        combined: {
          ...candidate(combined, host: companion),
          'formatStreams': [
            {
              'url': path,
              'itag': '18',
              'type': 'video/mp4',
              'quality': 'medium'
            },
          ],
        },
      };
      respond = (request) async => _json(
          request.url.path.endsWith('/search')
              ? rows.values.toList()
              : rows[request.url.pathSegments.last]!,
          request);
      final probes = <String>[];
      MusicRecommendationPlayability.installForTesting(db,
          primary: server, respectStartupPriority: false,
          preflight: (upload, destination, current) async {
        probes.add(upload.videoId);
        expect(upload.adaptiveFormats ?? [], isEmpty);
        expect(upload.formatStreams!.single.url, '${server.url}$path');
        return true;
      });
      final versions =
          await catalog.findMusicVersions(original, isCurrent: () => true);
      expect(probes, [combined]);
      expect(versions.single.videoId, combined);
      expect(versions.single.formatStreams!.single.url, '${server.url}$path');
      expect(versions.single.adaptiveFormats ?? [], isEmpty);
    });

    test('Other versions carries public search evidence through fresh detail',
        () async {
      final original = (await _playingSong()).copyWith(isListed: true);
      final server = await db.getCurrentlySelectedServer();
      final listed =
          Video.fromJson(candidate(_discoveryId(1))).copyWith(isListed: null);
      final private = listed.copyWith(videoId: _discoveryId(2));
      final bound = listed.copyWith(videoId: _discoveryId(3));
      final unlisted =
          listed.copyWith(videoId: _discoveryId(4), isListed: false);
      final api = _VersionCatalogApi([
        listed,
        private,
        bound,
        unlisted
      ], {
        listed.videoId: listed,
        private.videoId: private.copyWith(isListed: false),
        bound.videoId:
            bound.copyWith(watchSource: WatchVideoAccount.fromServer(server)),
      });
      catalog = InvidiousMusicCatalogService(api: api);
      final probes = <String>[];
      MusicRecommendationPlayability.installForTesting(db,
          primary: server, respectStartupPriority: false,
          preflight: (item, admitted, current) async {
        probes.add(item.videoId);
        return true;
      });
      final updates = <List<Video>>[];
      final versions = await catalog.findMusicVersions(original,
          isCurrent: () => true, onPartialResults: updates.add);
      final only = versions.single;
      expect(only.videoId, listed.videoId);
      expect(only.isListed, isTrue);
      expect(only.watchSource, isNull);
      expect(canSelectMusicVersion(only, db), isTrue);
      expect(probes, [listed.videoId]);
      expect(api.detailRequests,
          unorderedEquals([listed.videoId, private.videoId, bound.videoId]));
      expect(updates.single.map((item) => item.videoId), [listed.videoId]);
    });

    test('Other versions ignores local selections and retires stale results',
        () async {
      final original = (await _playingSong()).copyWith(isListed: true);
      final server = await db.getCurrentlySelectedServer();
      for (final unavailable in [
        original.copyWith(downloadPlaybackOnly: true),
        original.copyWith(isListed: false),
        original.copyWith(
            isListed: null, playbackConnection: BackendPlayback(server)),
        original.copyWith(watchSource: WatchVideoAccount.fromServer(server)),
      ]) {
        expect(
            await catalog.findMusicVersions(unavailable, isCurrent: () => true),
            isEmpty);
      }
      expect(requests, isEmpty);
      final started = Completer<void>();
      final resume = Completer<void>();
      var current = true;
      respond = (request) async {
        if (!started.isCompleted) started.complete();
        await resume.future;
        return _json([candidate(alternate)], request);
      };
      final updates = <List<Video>>[];
      final pending = catalog.findMusicVersions(original,
          isCurrent: () => current, onPartialResults: updates.add);
      // Revocation may end with a cancellation or an empty result.
      final settled = pending.then((items) => items.isEmpty,
          onError: (Object error) => error is MusicCatalogException);
      await started.future.timeout(const Duration(seconds: 3));
      current = false;
      resume.complete();
      expect(await settled, isTrue);
      expect(updates.expand((rows) => rows), isEmpty);
      expect(requests.where((request) => request.url.path.contains('/videos/')),
          isEmpty);
    });

    test(
      'ranks the verified recording first and preserves the original entry',
      () async {
        final original = (await _playingSong()).copyWith(queueEntryId: 'dup-2');
        final uncertain = candidate(
          _discoveryId(2),
          channel: 'UC9999999999999999999999',
        );
        respond = (req) async => req.url.path.endsWith('/search')
            ? _json([uncertain, candidate(_songId), candidate(alternate)], req)
            : _json(candidate(req.url.pathSegments.last), req);
        final result = await catalog.prepareAlternateUpload(
          original,
          isCurrent: () => true,
        );
        expect(result.status, MusicAlternateUploadStatus.ready);
        final upload = result.automatic!;
        final playback = MusicAlternateUpload(upload).playbackFor(original);
        expect(upload.videoId, alternate);
        expect(
          upload.adaptiveFormats!.single.url,
          '$origin/videoplayback?id=$alternate',
        );
        expect(playback.videoId, _songId);
        expect(playback.queueEntryId, 'dup-2');
        expect(playback.musicMetadata, original.musicMetadata);
        expect(requests.map((req) => req.url.path), [
          '/api/v1/search',
          '/api/v1/videos/$alternate',
        ]);
      },
    );

    test(
        'blocked copies fall through to the same artist, then a credited cover',
        () async {
      final original = (await _playingSong()).copyWith(isListed: true);
      final edition = _discoveryId(4);
      final cover = _discoveryId(5);
      final rows = [
        {
          ...candidate(cover, channel: 'UC1234567890123456789012'),
          'author': 'Another singer',
          'title': 'Another singer - Test song (Test artist Cover)',
          'lengthSeconds': 231,
        },
        {
          ...candidate(edition),
          'title': 'Test artist - Test song (Acoustic)',
          'lengthSeconds': 223,
        },
        for (var i = 1; i <= 3; i++) candidate(_discoveryId(i)),
      ];
      respond = (request) async {
        if (request.url.path.endsWith('/search')) return _json(rows, request);
        final id = request.url.pathSegments.last;
        final row = rows.singleWhere((row) => row['videoId'] == id);
        return _json({
          ...row,
          if (id != edition && id != cover) 'adaptiveFormats': [],
        }, request);
      };

      final result =
          await catalog.prepareAlternateUpload(original, isCurrent: () => true);
      expect(result.automatic?.videoId, edition);
      expect(result.sameRecording, isFalse);
      expect(result.automatic?.canRoutePublicly, isTrue);
      final next = await result.remainingCandidates!.next(() => true);
      expect(next.automatic?.videoId, cover);
      expect(next.sameRecording, isFalse);
      expect(next.remainingCandidates?.hasNext, isTrue);
      expect(
          requests.where((r) => r.url.path.endsWith('/search')), hasLength(1));
    });

    test('public recovery with missing duration skips unrelated namesakes',
        () async {
      final original =
          (await _playingSong()).copyWith(isListed: true, lengthSeconds: null);
      final wrong = {
        ...candidate(_discoveryId(2), channel: 'UC1234567890123456789012'),
        'author': 'Other artist',
        'title': 'Other artist - Test song',
      };
      final hidden = {...candidate(_discoveryId(3)), 'isListed': false};
      final exact = candidate(alternate);
      respond = (request) async => request.url.path.endsWith('/search')
          ? _json([wrong, hidden, exact], request)
          : _json(exact, request);
      final result =
          await catalog.prepareAlternateUpload(original, isCurrent: () => true);
      expect(result.automatic?.videoId, alternate);
      expect(requests.map((r) => r.url.path),
          ['/api/v1/search', '/api/v1/videos/$alternate']);
      requests.clear();
      final restricted = await catalog.prepareAlternateUpload(
          original.copyWith(isListed: false),
          isCurrent: () => true);
      expect(restricted.status, MusicAlternateUploadStatus.exhausted);
      expect(requests, isEmpty);
    });

    test('only failed public playback follows a cursor to a fresh cover search',
        () async {
      final original = (await _playingSong()).copyWith(isListed: true);
      final cover = {
        ...candidate(_discoveryId(2), channel: 'UC1234567890123456789012'),
        'title': 'Another singer - Test song (Test artist Cover)',
        'author': 'Another singer',
        'lengthSeconds': 230,
      };
      final exact = candidate(alternate);
      final queries = <String>[];
      respond = (request) async {
        if (request.url.path.endsWith('/search')) {
          final query = request.url.queryParameters['q']!;
          queries.add(query);
          return _json(
              query.endsWith(' cover') ? [exact, cover] : [exact], request);
        }
        return _json(request.url.pathSegments.last == alternate ? exact : cover,
            request);
      };
      final first =
          await catalog.prepareAlternateUpload(original, isCurrent: () => true);
      expect(first.automatic?.videoId, alternate);
      expect(queries, ['Test artist Test song']);
      final second = await first.remainingCandidates!.next(() => true);
      expect(second.automatic?.videoId, cover['videoId']);
      expect(second.sameRecording, isFalse);
      expect(queries, ['Test artist Test song', 'Test artist Test song cover']);
      expect(
          requests.where((r) => r.url.path.endsWith(alternate)), hasLength(1));
      expect(second.remainingCandidates, isNull);
    });

    test('an alternate keeps the admitted default combined audio rendition',
        () async {
      final original = (await _playingSong()).copyWith(isListed: true);
      final base = candidate(alternate);
      final detail = {
        ...base,
        'adaptiveFormats': [],
        'formatStreams': [
          for (final (id, url) in [
            ('fr', '/videoplayback?id=fr'),
            ('en', '/videoplayback?id=en'),
            ('en', 'https://other.example/videoplayback?id=en'),
          ])
            {
              'itag': '18',
              'type': 'video/mp4; codecs="avc1.42001E, mp4a.40.2"',
              'url': url,
              'audioTrack': {'id': id, 'audioIsDefault': id == 'en'},
            }
        ],
      };
      respond = (request) async => _json(
          request.url.path.endsWith('/search') ? [base] : detail, request);
      final result =
          await catalog.prepareAlternateUpload(original, isCurrent: () => true);
      expect(result.status, MusicAlternateUploadStatus.ready);
      final upload = result.automatic!;
      expect(upload.adaptiveFormats, isEmpty);
      expect(upload.formatStreams!.single.url, '$origin/videoplayback?id=en');
      expect(upload.formatStreams!.single.audioTrack?.id, 'en');
      expect(requests, hasLength(2));
    });

    for (final reverse in [false, true]) {
      test('checks the strongest search row ahead of weaker rows ($reverse)',
          () async {
        final exact = candidate(alternate);
        final rows = [
          candidate(_discoveryId(2))..remove('lengthSeconds'),
          {...candidate(_discoveryId(3)), 'lengthSeconds': 213},
          _musicVideo(_discoveryId(4)),
          exact,
        ];
        respond = (request) async {
          if (request.url.path.endsWith('/search')) {
            return _json(reverse ? rows.reversed.toList() : rows, request);
          }
          final id = request.url.pathSegments.last;
          return _json(
              id == alternate
                  ? exact
                  : {...candidate(id), 'title': 'Test song (Live)'},
              request);
        };

        final result = await catalog.prepareAlternateUpload(
          await _playingSong(),
          isCurrent: () => true,
        );
        expect(result.status, MusicAlternateUploadStatus.ready);
        expect(result.automatic?.videoId, alternate);
        expect(requests.map((request) => request.url.path), [
          '/api/v1/search',
          '/api/v1/videos/$alternate',
        ]);
      });
    }

    for (final changeAccount in [false, true]) {
      test(
          'a ranked page resumes once on its original account: changed=$changeAccount',
          () async {
        final other = _discoveryId(2);
        final uncertain = candidate(other, channel: 'UC9999999999999999999999');
        respond = (req) async {
          if (req.url.path.endsWith('/search')) {
            return _json([candidate(alternate), uncertain], req);
          }
          return _json(
              req.url.path.endsWith(alternate)
                  ? candidate(alternate)
                  : uncertain,
              req);
        };
        final result = await catalog.prepareAlternateUpload(
            await _playingSong(),
            isCurrent: () => true);
        final cursor = result.remainingCandidates!;
        expect(result.automatic?.videoId, alternate);
        expect(requests, hasLength(2));
        if (changeAccount) {
          await db.upsertServer(musicBackup);
          await db.useServer(musicBackup);
        }
        final next = cursor.next(() => true);
        final duplicate = await cursor.next(() => true);
        expect(duplicate.status, MusicAlternateUploadStatus.cancelled);
        final remaining = await next;
        expect(
            remaining.status,
            changeAccount
                ? MusicAlternateUploadStatus.cancelled
                : MusicAlternateUploadStatus.choose);
        expect(remaining.choices.map((v) => v.videoId),
            [if (!changeAccount) other]);
        expect(requests.map((req) => req.url.path), [
          '/api/v1/search',
          '/api/v1/videos/$alternate',
          if (!changeAccount) '/api/v1/videos/$other',
        ]);
      });
    }

    test('skips a preferred upload whose audio URL has conflicting tracks',
        () async {
      final replacement = _discoveryId(2);
      final ambiguous = candidate(alternate, trackIds: ['en', 'es']);
      final playable = candidate(replacement, audioType: '  AUDIO/MP4');
      respond = (request) async {
        if (request.url.path.endsWith('/search')) {
          return _json([ambiguous, playable], request);
        }
        return _json(
            request.url.path.endsWith(alternate) ? ambiguous : playable,
            request);
      };

      final result = await catalog.prepareAlternateUpload(
        await _playingSong(),
        isCurrent: () => true,
      );

      expect(result.status, MusicAlternateUploadStatus.ready);
      expect(result.automatic?.videoId, replacement);
      expect(result.automatic?.adaptiveFormats?.single.url,
          '$origin/videoplayback?id=$replacement');
      expect(requests.map((request) => request.url.path), [
        '/api/v1/search',
        '/api/v1/videos/$alternate',
        '/api/v1/videos/$replacement',
      ]);
    });

    for (final useChoice in [false, true]) {
      test(
          'an admitted playback backup cannot run a catalog search (choice=$useChoice)',
          () async {
        await setMusicSource();
        final plan = await ActivityInstanceRoute.resolve(
            db, InstanceActivity.music,
            publicContent: true);
        final route = useChoice
            ? BackendPlayback(musicBackup,
                activityRoute: ActivityInstanceRoute.forPlaybackChoice(
                    db, InstanceActivity.music, musicBackup))
            : BackendPlayback(musicPrimary, activityRoute: plan)
                .nextInstance(musicBackup);
        final song = (await _playingSong())
            .copyWith(isListed: true, playbackConnection: route);
        expect(route.isAdmitted(db), isTrue);
        final alternate =
            await catalog.findAlternateUploads(song, isCurrent: () => true);
        expect(alternate.status, MusicAlternateUploadStatus.cancelled);
        await expectLater(catalog.findMusicVideo(song, isCurrent: () => true),
            throwsA(isA<MusicCatalogException>()));
        expect(requests, isEmpty);
      });
    }

    test('changing Music first choice retires a playing catalog cursor',
        () async {
      await setMusicSource();
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.music,
          publicContent: true);
      final route = BackendPlayback(musicPrimary, activityRoute: plan);
      final song = (await _playingSong())
          .copyWith(isListed: true, playbackConnection: route);
      final second = _discoveryId(2);
      final rows = [
        candidate(alternate, host: musicPrimary.url),
        candidate(second, host: musicPrimary.url),
      ];
      respond = (req) async =>
          _json(req.url.path.endsWith('/search') ? rows : rows.first, req);
      final result =
          await catalog.prepareAlternateUpload(song, isCurrent: () => true);
      expect(result.automatic?.videoId, alternate);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(
              primaryChoice:
                  InstanceActivityPreferences.choiceId(musicBackup)));
      expect(route.isAdmitted(db), isTrue);
      final next = await result.remainingCandidates!.next(() => true);
      expect(next.status, MusicAlternateUploadStatus.cancelled);
      expect(requests.map((request) => request.url.path),
          ['/api/v1/search', '/api/v1/videos/$alternate']);
    });

    test('manual search uses sparse playlist labels on their owning account',
        () async {
      await setMusicSource();
      final original = Video(
          videoId: _songId,
          title: 'Test song',
          author: 'Test artist',
          authorId: _channelId,
          watchSource: WatchVideoAccount.fromServer(musicBackup));
      final other = _discoveryId(2);
      final right = candidate(alternate, host: musicBackup.url);
      respond = (req) async {
        if (req.url.path.endsWith('/search')) {
          expect(req.url.queryParameters['q'], 'Test artist Test song');
          return _json([right, candidate(other)], req);
        }
        return _json(
            req.url.path.endsWith(alternate)
                ? right
                : {
                    ...right,
                    'videoId': other,
                    'title': 'A different recording'
                  },
            req);
      };
      final automatic = await catalog.prepareAlternateUpload(
          original.copyWith(
              musicMetadata: const MusicMetadata(
                  title: 'Test song', artist: 'Test artist')),
          isCurrent: () => true);
      expect(automatic.status, MusicAlternateUploadStatus.exhausted);
      final idOnly = await catalog.findAlternateUploads(
          original.copyWith(title: _songId),
          isCurrent: () => true);
      expect(idOnly.status, MusicAlternateUploadStatus.exhausted);
      expect(requests, isEmpty);

      final manual =
          await catalog.findAlternateUploads(original, isCurrent: () => true);
      expect(manual.status, MusicAlternateUploadStatus.choose);
      expect(manual.automatic, isNull);
      expect(manual.choices.map((upload) => upload.videoId), [alternate]);
      expect(requests.map((req) => req.url.path), [
        '/api/v1/search',
        '/api/v1/videos/$alternate',
        '/api/v1/videos/$other',
      ]);
      expect(
          requests.map((req) => req.url.origin), everyElement(musicBackup.url));

      await db.deleteServerById(musicBackup);
      final removed =
          await catalog.findAlternateUploads(original, isCurrent: () => true);
      expect(removed.status, MusicAlternateUploadStatus.cancelled);
      expect(requests, hasLength(3));
    });

    test(
      'bounds ambiguous detail checks and offers only playable choices',
      () async {
        final candidates = [
          for (int i = 1; i <= 10; i++)
            candidate(_discoveryId(i), channel: 'UC9999999999999999999999'),
        ];
        respond = (req) async {
          if (req.url.path.endsWith('/search')) return _json(candidates, req);
          final id = req.url.pathSegments.last;
          final detail = candidates.firstWhere((row) => row['videoId'] == id);
          return _json(
            id == alternate ? {...detail, 'adaptiveFormats': []} : detail,
            req,
          );
        };
        final result = await catalog.prepareAlternateUpload(
          await _playingSong(),
          isCurrent: () => true,
        );
        expect(result.status, MusicAlternateUploadStatus.choose);
        expect(result.automatic, isNull);
        expect(result.choices.map((v) => v.videoId), [
          _discoveryId(2),
          _discoveryId(3),
        ]);
        expect(requests, hasLength(4));
      },
    );

    test(
        'an alternate uses only the selected NerdVPN onion account and backend',
        () async {
      const onion = 'http://$nerdVpnOnionHost';
      const public = 'https://invidious.nerdvpn.de';
      const signedPath = '/videoplayback?id=audio&sig=a%2Bb%2Fc&n=1&n=2';
      final platform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = platform);
      final selector = BackendSelector('ROUTE', const [
        BackendOption('saved', 'Saved'),
        BackendOption('playing', 'Playing'),
      ]);
      final account = selector.withSelection(
          const Server(
            url: onion,
            id: 'onion-account',
            customHeaders: {'X-Instance-Access': 'test-onion-only'},
          ),
          'saved');
      await db.upsertServer(account);
      await db.useServer(account);
      final route = BackendPlayback.manual(
          await db.getCurrentlySelectedServer(), 'playing');
      final original = (await _playingSong())
          .copyWith(playbackConnection: route, backendPlayback: route);
      final detail = candidate(alternate);
      final format = (detail['adaptiveFormats'] as List).single as Map;
      respond = (request) async {
        expect(request.url.origin, onion);
        expect(request.headers['Cookie'], 'ROUTE=playing');
        expect(request.headers['X-Instance-Access'], 'test-onion-only');
        if (request.url.path == '/api/v1/search') {
          return _json([detail], request);
        }
        return _json({
          ...detail,
          'adaptiveFormats': [
            for (final url in [
              'https://invidious.nerdvpn.de.example$signedPath',
              'https://user@invidious.nerdvpn.de$signedPath',
              'https://invidious.nerdvpn.de:8443$signedPath',
              'https://r1.googlevideo.com$signedPath',
              '$public/api/v1/auth/preferences',
              '$public/example.mp4',
              '$public$signedPath',
            ])
              {...format, 'url': url},
          ]
        }, request);
      };
      final result = await catalog.prepareAlternateUpload(original,
          expectedServer: account, isCurrent: () => true);
      expect(result.status, MusicAlternateUploadStatus.ready);
      expect(result.automatic!.adaptiveFormats!.map((f) => f.url),
          ['$onion$signedPath']);
      final plan = await resolveAudioPlaybackSources(
        video: MusicAlternateUpload(result.automatic!).playbackFor(original),
        offlineVideo: null,
        sessionId: 'onion-alternate',
        isCurrent: () => true,
      );
      final media = plan!.sources.single as ProgressiveAudioSource;
      expect(media.uri.toString(), '$onion$signedPath');
      expect(media.headers?['Cookie'], 'ROUTE=playing');
      expect(media.headers?['X-Instance-Access'], 'test-onion-only');
      expect(media.mediaCompanions, isNull);
      expect(requests.map((r) => r.url.path),
          ['/api/v1/search', '/api/v1/videos/$alternate']);
    });

    for (final atSearch in [true, false]) {
      test(
          'alternate lookup logs the API route and HTTP status (search=$atSearch)',
          () async {
        final logs = <LogRecord>[];
        final level = Logger.root.level;
        Logger.root.level = Level.ALL;
        final logging = Logger.root.onRecord.listen(logs.add);
        addTearDown(() async {
          await logging.cancel();
          Logger.root.level = level;
        });
        const credential = 'test-account-credential';
        const signature = 'test-sensitive-signature';
        const message = 'provider-private-detail';
        final account = (await db.getCurrentlySelectedServer())
            .copyWith(customHeaders: {'X-Instance-Access': credential});
        await db.upsertServer(account);
        respond = (request) async {
          expect(request.headers['X-Instance-Access'], credential);
          if (!atSearch && request.url.path == '/api/v1/search') {
            return _json([candidate(alternate)], request);
          }
          if (!request.url.path.startsWith('/after-redirect')) {
            return http.Response('', 302, request: request, headers: {
              'location': '/after-redirect/$signature?token=$credential',
            });
          }
          return http.Response(jsonEncode({'error': message}), 503,
              headers: {'content-type': 'application/json'}, request: request);
        };
        final result = await catalog.prepareAlternateUpload(
            await _playingSong(),
            isCurrent: () => true);
        final error = result.failure as InvidiousServiceError;
        expect(error.errorCode, message);
        expect(error.message, 'Request failed with HTTP 503');
        final logged = logs.map((r) => '${r.message} ${r.error}').join('\n');
        expect(logged,
            contains('GET ${atSearch ? urlSearch : urlGetVideo}, status: 503'));
        for (final private in [
          'Test artist',
          'Test song',
          'Test+artist',
          'Test%20artist',
          signature,
          credential,
          message,
          alternate,
        ]) {
          expect(logged, isNot(contains(private)));
        }
      });
    }

    for (final deadline in [null, DateTime.utc(2040)]) {
      test(
          'NerdVPN access cooldown interrupts alternate matching (deadline=$deadline)',
          () async {
        respond = (_) async =>
            throw NerdVpnAccessRequired('rateLimited', retryAt: deadline);
        final result = await catalog.prepareAlternateUpload(
            await _playingSong(),
            isCurrent: () => true);
        expect(result.status, MusicAlternateUploadStatus.rateLimited);
        expect((result.failure as NerdVpnAccessRequired).retryAt, deadline);
        expect(requests.map((r) => r.url.path), ['/api/v1/search']);
      });
    }

    for (final atSearch in [true, false]) {
      test(
        'refuses cross-origin ${atSearch ? 'search' : 'detail'} redirect before contact',
        () async {
          respond = (req) async {
            if (!atSearch && req.url.path.endsWith('/search')) {
              return _json([candidate(alternate)], req);
            }
            return http.Response(
              '',
              302,
              request: req,
              headers: {'location': 'https://youtube.com/watch?v=$alternate'},
            );
          };
          final result = await catalog.prepareAlternateUpload(
            await _playingSong(),
            isCurrent: () => true,
          );
          expect(result.status, MusicAlternateUploadStatus.blockedOrigin);
          expect(requests.every((req) => req.url.origin == origin), isTrue);
          expect(requests, hasLength(atSearch ? 1 : 2));
        },
      );
    }

    test(
      'refuses off-instance audio and never returns the foreign URL',
      () async {
        respond = (req) async => req.url.path.endsWith('/search')
            ? _json([candidate(alternate)], req)
            : _json(candidate(alternate, host: 'https://unknown.example'), req);
        final result = await catalog.prepareAlternateUpload(
          await _playingSong(),
          isCurrent: () => true,
        );
        expect(result.status, MusicAlternateUploadStatus.blockedOrigin);
        expect(result.choices, isEmpty);
        expect(result.automatic, isNull);
        expect(requests.every((req) => req.url.origin == origin), isTrue);
      },
    );

    for (final status in [429, 503]) {
      test(
        'HTTP $status terminates lookups and preserves instance failure',
        () async {
          respond = (req) async => req.url.path.endsWith('/search')
              ? _json([candidate(alternate), candidate(_discoveryId(2))], req)
              : http.Response(
                  '',
                  status,
                  request: req,
                  headers: {if (status == 429) 'retry-after': '500'},
                );
          final original = await _playingSong();
          final result = await catalog.prepareAlternateUpload(
            original,
            isCurrent: () => true,
          );
          expect(
            result.status,
            status == 429
                ? MusicAlternateUploadStatus.rateLimited
                : MusicAlternateUploadStatus.instanceUnavailable,
          );
          expect((result.failure as InvidiousServiceError).statusCode, status);
          if (status == 429) {
            final again = await catalog.prepareAlternateUpload(
              original,
              isCurrent: () => true,
            );
            expect(again.status, MusicAlternateUploadStatus.rateLimited);
          }
          expect(requests, hasLength(2));
        },
      );
    }

    test(
      'unreachable instance stays distinct from search exhaustion',
      () async {
        respond = (_) async => throw const SocketException('offline');
        final result = await catalog.prepareAlternateUpload(
          await _playingSong(),
          isCurrent: () => true,
        );
        expect(result.status, MusicAlternateUploadStatus.instanceUnavailable);
        expect(requests, hasLength(1));
      },
    );
  });

  group('playlist recording availability', () {
    const missingBody = '{"error":"Video unavailable"}';
    const missing500 = '{"error":"This video is unavailable"}';
    const jsonHeaders = {'content-type': 'application/json'};

    test('recognizes the exact unavailable-recording JSON on HTTP 500',
        () async {
      respond = (request) async => http.Response(missing500, 500,
          request: request, headers: jsonHeaders);
      expect(
          await catalog.checkRecordingAvailability(_songId,
              isCurrent: () => true),
          MusicRecordingAvailability.missing);
    });

    test('checks the current metadata after a recording-specific 404',
        () async {
      respond = (request) async => http.Response(missingBody, 404,
          request: request, headers: jsonHeaders);
      expect(
          await catalog.checkRecordingAvailability(_songId,
              isCurrent: () => true),
          MusicRecordingAvailability.missing);

      respond = (request) async => _json(_song(), request);
      expect(
          await catalog.checkRecordingAvailability(_songId,
              isCurrent: () => true),
          MusicRecordingAvailability.available);
      expect(requests.map((request) => request.url.path),
          List.filled(2, '/api/v1/videos/$_songId'));
    });

    test('recognizes a private placeholder for the requested recording',
        () async {
      respond = (request) async =>
          _json({..._song(), 'title': '[Private video]'}, request);
      expect(
          await catalog.checkRecordingAvailability(_songId,
              isCurrent: () => true),
          MusicRecordingAvailability.missing);
    });

    for (final (body, status, headers) in [
      ('Not Found', 404, const <String, String>{}),
      ('{"error":"Backend not found"}', 404, jsonHeaders),
      (missingBody, 404, const {'content-type': 'text/html'}),
      (missingBody, 410, const {'retry-after': '600'}),
      (missingBody, 500, jsonHeaders),
      ('This video is unavailable', 500, const {'content-type': 'text/plain'}),
      (missing500, 500, const {'content-type': 'text/html'}),
      (missing500, 500, const {'retry-after': '0'}),
      (missing500, 500, const {'retry-after': 'invalid'}),
      (missing500, 403, jsonHeaders),
      ('{"error":"Temporarily unavailable"}', 503, jsonHeaders),
      ('{"error":"Unauthorized"}', 403, jsonHeaders),
      ('', 200, jsonHeaders),
    ]) {
      test('does not infer absence from HTTP $status and $body ($headers)',
          () async {
        respond = (request) async =>
            http.Response(body, status, request: request, headers: headers);
        await expectLater(
            catalog.checkRecordingAvailability(_songId, isCurrent: () => true),
            throwsA(isA<InvidiousServiceError>()));
      });
    }

    test('rejects a valid response describing a different recording', () async {
      respond = (request) async =>
          _json({..._discoveryVideo(0), 'title': '[Private video]'}, request);
      await expectLater(
          catalog.checkRecordingAvailability(_songId, isCurrent: () => true),
          throwsFormatException);
    });

    for (final switchServer in [false, true]) {
      test(
          'discards a missing response after '
          '${switchServer ? 'a server switch' : 'caller cancellation'}',
          () async {
        var current = true;
        final started = Completer<http.Request>();
        final pending = Completer<http.Response>();
        respond = (request) {
          started.complete(request);
          return pending.future;
        };
        final check = catalog.checkRecordingAvailability(_songId,
            isCurrent: () => current);
        final request = await started.future;
        if (switchServer) {
          const other = Server(url: 'https://other.example');
          await db.upsertServer(other);
          await db.useServer(other);
        } else {
          current = false;
        }
        pending.complete(http.Response(missingBody, 404,
            request: request, headers: jsonHeaders));
        await expectLater(check,
            throwsA(anyOf(isA<MusicCatalogException>(), isA<StateError>())));
      });
    }
  });

  group('saved public playlist overlap', () {
    const source = 'PLsource';
    const weak = 'PLweak';
    const strong = 'PLstrong';
    const disjoint = 'PLdisjoint';
    const private = 'PLprivate';
    const unknown = 'PLunknown';
    const unavailable = 'PLunavailable';
    const otherSong = 'aaaaaaaaaaa';
    const unrelatedSong = 'bbbbbbbbbbb';

    Map<String, Object?> page(String id, List<Object> songs,
            {bool? listed = true}) =>
        {
          ..._playlist(songs: songs, count: songs.length),
          'playlistId': id,
          'title': 'Current title for $id',
          if (listed != null) 'isListed': listed,
        };

    Future<List<String>> findMatches(
        {String playlistId = source,
        List<String> candidates = const [weak],
        bool Function()? isCurrent}) async {
      final result = await catalog.findPlaylistsWithSongsInCommon(
          playlistId, candidates,
          isCurrent: isCurrent ?? () => true);
      return result.map((entry) => entry.id).toList();
    }

    test('ranks unique verified track IDs and skips absent or private lists',
        () async {
      final pages = {
        source: page(source, [_song(), _song(id: otherSong)]),
        weak: page(weak, [_song(), _song(), _song()]),
        strong: page(strong, [_song(), _song(id: otherSong)]),
        disjoint: page(disjoint, [_song(id: unrelatedSong)]),
        private: page(private, [_song(), _song(id: otherSong)], listed: false),
        unknown: page(unknown, [_song()], listed: null),
      };
      respond = (request) async {
        final id = request.url.pathSegments.last;
        if (id == unavailable) {
          return http.Response('{"error":"Not found"}', 404, request: request);
        }
        return _json(pages[id]!, request);
      };

      final results = await catalog.findPlaylistsWithSongsInCommon(
          source,
          [
            'IVPaccount',
            'local:mine',
            'RDmix',
            'OLAK5uy_album',
            source,
            weak,
            weak,
            private,
            unavailable,
            strong,
            unknown,
            disjoint,
            'PLoverBudget',
          ],
          isCurrent: () => true);

      expect(results.map((entry) => entry.id), [strong, weak]);
      expect(results.first.title, 'Current title for $strong');
      expect(requests.map((request) => request.url.pathSegments.last),
          [source, weak, private, unavailable, strong, unknown, disjoint]);
      for (final request in requests) {
        expect(request.url.origin, 'https://invidious.example');
        expect(request.url.pathSegments.take(3), ['api', 'v1', 'playlists']);
        expect(request.url.queryParameters['page'], '1');
      }
    });

    test('publishes each confirmed match while a slower candidate is pending',
        () async {
      final release = Completer<void>();
      final laterReady = Completer<void>();
      final snapshots = <List<String>>[];
      var active = 0;
      var peak = 0;
      respond = (request) async {
        final id = request.url.pathSegments.last;
        active++;
        if (active > peak) peak = active;
        try {
          if (id == weak) await release.future;
          return _json(
              page(id, [
                _song(),
                if (id == source || id == strong) _song(id: otherSong),
              ]),
              request);
        } finally {
          active--;
        }
      };

      final result = catalog.findPlaylistsWithSongsInCommon(
          source, [weak, strong, unknown],
          isCurrent: () => true,
          onProgress: (rows) {
            final ids = rows.map((row) => row.id).toList();
            snapshots.add(ids);
            if (ids.length == 2) laterReady.complete();
          });
      try {
        await laterReady.future.timeout(const Duration(seconds: 5));
        expect(peak, 2);
        expect(snapshots, [
          [strong],
          [strong, unknown]
        ]);
      } finally {
        release.complete();
      }
      expect((await result).map((row) => row.id), [strong, weak, unknown]);
      expect(snapshots.last, [strong, weak, unknown]);
    });

    test('never checks candidates for empty, unlisted or unknown sources',
        () async {
      for (final (index, data) in [
        page(source, []),
        page(source, [_song()], listed: false),
        page(source, [_song()], listed: null),
        page(source, [
          {..._song(), 'title': '[Private video]'}
        ]),
      ].indexed) {
        requests.clear();
        final id = '$source$index';
        respond =
            (request) async => _json({...data, 'playlistId': id}, request);
        expect(await findMatches(playlistId: id), isEmpty);
        expect(requests.single.url.pathSegments.last, id);
      }
      requests.clear();
      expect(await findMatches(playlistId: 'IVPaccount'), isEmpty);
      expect(await findMatches(candidates: ['IVPaccount', source]), isEmpty);
      expect(requests, isEmpty);
    });

    test('an open Music playlist checks public bookmarks on its own account',
        () async {
      await setMusicSource();
      final library = MusicLibraryService.forProfile(db, db.profileId);
      for (final id in [weak, unknown]) {
        await library.save(MusicLibraryEntry(
            kind: MusicLibraryKind.playlist,
            id: id,
            title: id,
            isListed: id == weak ? true : null));
      }
      final origin = WatchVideoAccount.fromServer(musicPrimary);
      var listed = true;
      respond = (request) async {
        expect(request.url.origin, musicPrimary.url);
        final id = request.url.pathSegments.last;
        return _json(
            page(id, [_song()], listed: id == source || listed), request);
      };
      Future<List<MusicPlaylist>> check() =>
          catalog.findPlaylistsWithSongsInCommon(source, [unknown, weak],
              catalogAccount: origin, isCurrent: () => true);
      expect((await check()).single.id, weak);
      expect(requests.map((r) => r.url.pathSegments.last), [source, weak]);
      listed = false;
      expect(await check(), isEmpty);
      requests.clear();
      expect(await check(), isEmpty);
      expect(requests, isEmpty);
    });

    test('a retired shelf stops before requesting any candidate', () async {
      var current = true;
      respond = (request) async {
        current = false;
        return _json(page(source, [_song()]), request);
      };
      await expectLater(
        findMatches(isCurrent: () => current),
        throwsA(isA<MusicCatalogException>()),
      );
      expect(requests.single.url.pathSegments.last, source);
    });

    test('a rate limit stops further candidate requests', () async {
      final disjointStarted = Completer<void>();
      final releaseDisjoint = Completer<void>();
      respond = (request) async {
        final id = request.url.pathSegments.last;
        if (id == strong) {
          await disjointStarted.future;
          return http.Response('{"error":"Rate limit"}', 429, request: request);
        }
        if (id == disjoint) {
          disjointStarted.complete();
          await releaseDisjoint.future;
        }
        return _json(page(id, [_song()]), request);
      };
      try {
        expect(
            await findMatches(candidates: [weak, strong, disjoint, unknown])
                .timeout(const Duration(seconds: 5)),
            [weak]);
        expect(requests.map((request) => request.url.pathSegments.last),
            [source, weak, strong, disjoint]);
      } finally {
        releaseDisjoint.complete();
      }
    });
  });

  test(
      'ordinary and verified song search skip unavailable rows before any detail lookup',
      () async {
    final rows = [
      {..._discoveryVideo(0), 'isUpcoming': true, 'lengthSeconds': 0},
      {..._discoveryVideo(1), 'isListed': false},
      {..._discoveryVideo(2), 'title': '[Deleted video]'},
      {..._discoveryVideo(3), 'paid': true},
      {..._discoveryVideo(4), 'liveNow': true},
      _discoveryVideo(5),
    ];
    respond = (request) async =>
        _json(request.url.path.endsWith('/search') ? rows : rows.last, request);
    final songs = await catalog.searchSongs('Song');
    expect(songs.single.videoId, _discoveryId(5));
    final page =
        await catalog.searchPage('Song', MusicCatalogSearchType.songs, 1);
    expect(page.hits.single.id, songs.single.videoId);
    expect(page.rawCount, 6);
    final verified = await catalog.searchVerifiedSongsPage('Song', 1);
    expect(verified.hits.single.id, songs.single.videoId);
    expect(
        requests
            .where((request) => request.url.path.startsWith('/api/v1/videos/'))
            .map((request) => request.url.pathSegments.last),
        [songs.single.videoId]);
  });

  test('a recent scoped playback breaks a voice tie without probing the rows',
      () async {
    final server = await db.getCurrentlySelectedServer();
    final first = _discoveryId(0);
    final recent = _discoveryId(1);
    respond = (request) async =>
        _json([_song(id: first), _song(id: recent)], request);
    final history = MusicAvailabilityHistory.forConnection(db, server);
    history.recordPlayed(recent);
    expect((await catalog.searchAutomaticSongs('Test song')).first.videoId,
        recent);
    expect((await catalog.searchSongs('Test song')).first.videoId, first);
    expect(requests.map((request) => request.url.path), ['/api/v1/search']);
  });

  group('stock Music search pages', () {
    test('mixed page keeps wire order and tracks filtered raw rows', () async {
      await db.saveSetting(SettingsValue(browsingCountry, 'DE'));
      const later = 'aaaaaaaaaaa';
      respond = (request) async => request.url.pathSegments.last == _channelId
          ? _json(_channel(), request)
          : _json([
              _playlist(),
              _song(),
              {'type': 'movie', 'videoId': 'bbbbbbbbbbb'},
              {'type': 'channel', 'author': 'No channel ID'},
              _channel(),
              {..._song(), 'title': 'Duplicate title'},
              {'type': 'video', 'videoId': 'ccccccccccc'},
              'malformed row',
              {'type': 'video', 'videoId': later},
              _song(id: later),
            ], request);

      final page = await catalog.searchPage(
          ' Café & live ', MusicCatalogSearchType.all, 2);
      final url = requests.first.url;
      expect(url.origin, 'https://invidious.example');
      expect(url.path, '/api/v1/search');
      expect(url.queryParameters, {
        'q': 'Café & live',
        'type': 'all',
        'page': '2',
        'region': 'DE',
        'local': 'true',
      });
      expect(page.rawCount, 10);
      expect(page.rawKeys, [
        'playlists:$_playlistId',
        'songs:$_songId',
        'artists:$_channelId',
        'songs:$_songId',
        'songs:ccccccccccc',
        'songs:$later',
        'songs:$later',
      ]);
      expect(page.hits.map((hit) => hit.key), [
        'playlists:$_playlistId',
        'songs:$_songId',
        'artists:$_channelId',
        'songs:$later',
      ]);
      expect((page.hits[0] as MusicCatalogPlaylistHit).playlist.title,
          'Test playlist');
      expect((page.hits[1] as MusicCatalogSongHit).track.title, 'Test song');
      expect(
          (page.hits[2] as MusicCatalogArtistHit).artist.name, 'Test artist');
      expect(requests.last.url.path, '/api/v1/channels/$_channelId');
    });

    for (final (filter, stockType, row, key) in [
      (MusicCatalogSearchType.songs, 'video', _song(), 'songs:$_songId'),
      (
        MusicCatalogSearchType.artists,
        'channel',
        _channel(),
        'artists:$_channelId'
      ),
      (
        MusicCatalogSearchType.albums,
        'playlist',
        {..._playlist(), 'playlistId': 'VL$_albumId'},
        'albums:$_albumId'
      ),
      (
        MusicCatalogSearchType.playlists,
        'playlist',
        _playlist(),
        'playlists:$_playlistId'
      ),
    ]) {
      test('$filter forwards the typed stock page', () async {
        final other =
            filter == MusicCatalogSearchType.songs ? _channel() : _song();
        respond = (request) async => request.url.pathSegments.last == _channelId
            ? _json(_channel(), request)
            : _json([other, row], request);
        final page = await catalog.searchPage('typed', filter, 3);
        expect(requests.first.url.queryParameters, {
          'q': 'typed',
          'type': stockType,
          'page': '3',
          'region': 'US',
          'local': 'true',
        });
        expect(page.hits.single.key, key);
        expect(page.rawKeys, [
          filter == MusicCatalogSearchType.songs
              ? 'artists:$_channelId'
              : 'songs:$_songId',
          key,
        ]);
        expect(page.rawCount, 2);
      });
    }

    test('distinguishes same-named releases and ordinary playlists', () async {
      respond = (request) async => _json([
            {..._playlist(), 'title': 'Same name'},
            {
              ..._playlist(),
              'playlistId': 'VL$_albumId',
              'title': 'Same name',
              'authorId': _channelId,
              'playlistThumbnail': '/vi/$_songId/mqdefault.jpg',
            },
          ], request);
      final albums = await catalog.searchAlbums('Same name');
      expect(albums.single.id, _albumId);
      expect(albums.single.title, 'Same name');
      expect(albums.single.artistLinks.single.id, _channelId);
      expect(albums.single.thumbnails.single.url, '/vi/$_songId/mqdefault.jpg');
      final playlists = await catalog.searchPlaylists('Same name');
      expect(playlists.single.id, _playlistId);
      expect(playlists.single.title, 'Same name');
      expect(requests.map((request) => request.url.queryParameters['type']),
          ['playlist', 'playlist']);
    });

    test('checks exact artist IDs and skips ordinary verified channels',
        () async {
      const unrelated = 'UCaaaaaaaaaaaaaaaaaaaaaa';
      const wrongId = 'UCbbbbbbbbbbbbbbbbbbbbbb';
      const topic = 'UCcccccccccccccccccccccc';
      respond = (request) async {
        final key = request.url.pathSegments.last;
        if (key == 'search') {
          return _json([
            for (final id in [unrelated, wrongId, _channelId, topic])
              {..._channel(), 'authorId': id, 'authorVerified': true}
          ], request);
        }
        return _json({
          ..._channel(),
          'authorId': key == wrongId ? unrelated : key,
          'authorVerified': true,
          if (key == unrelated || key == topic) 'tabs': ['videos'],
          if (key == topic) ...{
            'author': 'Test artist - Topic',
            'autoGenerated': true,
          },
        }, request);
      };
      expect((await catalog.searchArtists('Test artist')).map((hit) => hit.id),
          [_channelId, topic]);
      expect(requests.skip(1).map((request) => request.url.pathSegments.last),
          [unrelated, wrongId, _channelId, topic]);
    });

    test('ready artists appear past an unresolved channel in source order',
        () async {
      const second = 'UCaaaaaaaaaaaaaaaaaaaaaa';
      const third = 'UCbbbbbbbbbbbbbbbbbbbbbb';
      final releaseFirst = Completer<void>();
      final thirdReady = Completer<void>();
      final snapshots = <List<String>>[];
      var active = 0;
      var peak = 0;
      respond = (request) async {
        final id = request.url.pathSegments.last;
        Map<String, Object?> channel(String id) =>
            {..._channel(), 'authorId': id};
        if (id == 'search') {
          return _json([
            channel(_channelId),
            _song(),
            channel(second),
            channel(_channelId),
            channel(third),
          ], request);
        }
        active++;
        if (active > peak) peak = active;
        if (id == _channelId) await releaseFirst.future;
        active--;
        return _json(channel(id), request);
      };

      final loading = catalog.searchPageProgressively(
          'Artist', MusicCatalogSearchType.all, 1,
          onProgress: (page) {
            final ids = page.hits.map((hit) => hit.id).toList();
            snapshots.add(ids);
            if (ids.contains(third) && !thirdReady.isCompleted) {
              thirdReady.complete();
            }
          },
          onArtistPreview: (_) =>
              fail('Mixed searches have no artist preview'));
      try {
        await thirdReady.future.timeout(const Duration(seconds: 5));
        expect(snapshots.last, [_songId, second, third]);
      } finally {
        releaseFirst.complete();
      }
      final page = await loading;
      expect(peak, 2);
      expect(page.hits.map((hit) => hit.key), [
        'artists:$_channelId',
        'songs:$_songId',
        'artists:$second',
        'artists:$third'
      ]);
    });

    for (final cooldown in [false, true]) {
      test(
          'previews indexed Topic artists before verification (cooldown: $cooldown)',
          () async {
        const topic = 'UCaaaaaaaaaaaaaaaaaaaaaa';
        final started = Completer<void>();
        final release = Completer<void>();
        final previews = <List<MusicCatalogArtistHit>>[];
        respond = (request) async {
          if (request.url.pathSegments.last == 'search') {
            return _json([
              _channel(),
              {
                'type': 'channel',
                'authorId': topic,
                'author': 'Test artist - Topic',
                'autoGenerated': true,
              },
            ], request);
          }
          expect(request.url.pathSegments.last, _channelId);
          started.complete();
          await release.future;
          return cooldown
              ? http.Response('{"error":"Retry later"}', 429,
                  headers: {
                    'content-type': 'application/json',
                    'retry-after': '30',
                  },
                  request: request)
              : _json(_channel(), request);
        };

        final result = catalog.searchPage(
            'Test artist', MusicCatalogSearchType.artists, 1,
            onArtistPreview: previews.add);
        final checked = expectLater(
          result,
          cooldown
              ? throwsA(isA<InvidiousServiceError>().having(
                  (error) => error.retryAfter,
                  'retryAfter',
                  const Duration(seconds: 30)))
              : completion(isA<MusicCatalogSearchPage>().having(
                  (page) => page.hits.map((hit) => hit.key),
                  'ordered hits',
                  ['artists:$_channelId', 'artists:$topic'])),
        );
        try {
          await started.future.timeout(const Duration(seconds: 5));
          expect(previews.single.map((hit) => hit.artist.id), [topic]);
        } finally {
          release.complete();
        }
        await checked;
        expect(
            previews.map((snapshot) => snapshot.map((hit) => hit.artist.id)), [
          [topic],
          if (!cooldown) [_channelId, topic],
        ]);
      });
    }

    test(
        'keeps indexed Topic artists and other hits when a channel returns 500',
        () async {
      const broken = 'UCaaaaaaaaaaaaaaaaaaaaaa';
      const topic = 'UCbbbbbbbbbbbbbbbbbbbbbb';
      respond = (request) async {
        switch (request.url.pathSegments.last) {
          case 'search':
            return _json([
              _song(),
              {..._channel(), 'authorId': broken},
              {
                'type': 'channel',
                'authorId': topic,
                'author': 'Test artist - Topic',
                'autoGenerated': true,
              },
              _channel(),
            ], request);
          case broken:
            return http.Response('{"error":"Channel unavailable"}', 500,
                headers: {'content-type': 'application/json'},
                request: request);
          case _channelId:
            return _json(_channel(), request);
          default:
            fail('Unexpected channel request: ${request.url.path}');
        }
      };
      final page = await catalog.searchPage(
          'Test artist', MusicCatalogSearchType.all, 1);
      expect(page.hits.map((hit) => hit.key),
          ['songs:$_songId', 'artists:$topic', 'artists:$_channelId']);
      expect((page.hits[1] as MusicCatalogArtistHit).artist.name,
          'Test artist - Topic');
      expect(requests.map((r) => r.url.pathSegments.last),
          ['search', broken, _channelId]);
    });

    test('reports artist verification cooldowns without waiting for peers',
        () async {
      const second = 'UCaaaaaaaaaaaaaaaaaaaaaa';
      const third = 'UCbbbbbbbbbbbbbbbbbbbbbb';
      final secondStarted = Completer<void>();
      final finishSecond = Completer<void>();
      respond = (request) async {
        final id = request.url.pathSegments.last;
        if (id == 'search') {
          return _json([
            _channel(),
            {..._channel(), 'authorId': second},
            {..._channel(), 'authorId': third},
          ], request);
        }
        if (id == _channelId) {
          await secondStarted.future;
          return http.Response('{"error":"Retry later"}', 500,
              headers: {
                'content-type': 'application/json',
                'retry-after': '30',
              },
              request: request);
        }
        expect(id, second);
        secondStarted.complete();
        await finishSecond.future;
        return http.Response('{"error":"Rate limit"}', 429,
            headers: {'retry-after': '0'}, request: request);
      };
      try {
        await expectLater(
            catalog
                .searchArtists('Test artist')
                .timeout(const Duration(seconds: 2)),
            throwsA(isA<InvidiousServiceError>().having((e) => e.retryAfter,
                'retryAfter', const Duration(seconds: 30))));
      } finally {
        if (!secondStarted.isCompleted) secondStarted.complete();
        finishSecond.complete();
      }
      await Future<void>.delayed(Duration.zero);
      expect(requests.map((request) => request.url.pathSegments.last),
          ['search', _channelId, second]);
    });

    test('a retired artist query stops before the next verification batch',
        () async {
      const other = 'UCaaaaaaaaaaaaaaaaaaaaaa';
      const later = 'UCbbbbbbbbbbbbbbbbbbbbbb';
      var current = true;
      respond = (request) async {
        final id = request.url.pathSegments.last;
        if (id == 'search') {
          return _json([
            _channel(),
            {..._channel(), 'authorId': other},
            {..._channel(), 'authorId': later},
          ], request);
        }
        current = false;
        return _json({..._channel(), 'authorId': id}, request);
      };

      await expectLater(
          catalog.searchPage('Artist', MusicCatalogSearchType.artists, 1,
              isCurrent: () => current),
          throwsA(isA<MusicCatalogException>()));
      expect(requests.map((request) => request.url.pathSegments.last),
          isNot(contains(later)));
    });

    test('a retired request cannot publish a delayed mixed page', () async {
      final started = Completer<http.Request>();
      final pending = Completer<http.Response>();
      respond = (request) {
        started.complete(request);
        return pending.future;
      };
      var current = true;
      final search = catalog.searchPage(
          'retired', MusicCatalogSearchType.all, 2,
          isCurrent: () => current);
      final discarded =
          expectLater(search, throwsA(isA<MusicCatalogException>()));
      final request = await started.future;
      current = false;
      pending.complete(_json([_song()], request));
      await discarded;
      expect(requests, hasLength(1));
    });

    test('a failed mixed page can retry the same selected-instance request',
        () async {
      respond = (request) async => requests.length == 1
          ? http.Response('Unavailable', 503,
              request: request, headers: {'content-type': 'text/plain'})
          : _json([_song()], request);

      await expectLater(
          catalog.searchPage('retry', MusicCatalogSearchType.all, 2),
          throwsA(isA<InvidiousServiceError>()));
      await expectLater(
          catalog.searchPage('retry', MusicCatalogSearchType.all, 2,
              isCurrent: () => false),
          throwsA(isA<MusicCatalogException>()));
      expect(requests, hasLength(1));
      final page =
          await catalog.searchPage('retry', MusicCatalogSearchType.all, 2);
      expect(page.hits.single.key, 'songs:$_songId');
      expect(requests, hasLength(2));
      expect(requests.last.url, requests.first.url);
      expect(requests.last.url.queryParameters['page'], '2');
      expect(requests.last.url.host, 'invidious.example');
    });
  });

  test('artist releases exclude explicitly unlisted and account playlists',
      () async {
    respond = (request) async => _json({
          'playlists': [
            {'playlistId': 'PLvisible', 'title': 'Listed'},
            {'playlistId': 'PLprivate', 'title': 'Private', 'isListed': false},
            {
              'playlistId': 'PLaccount',
              'title': 'Account',
              'type': 'invidiousPlaylist'
            },
          ],
        }, request);
    final result = await catalog.getArtistReleases(_channelId);
    expect(result.releases.map((release) => release.id), ['PLvisible']);
  });

  test('artist releases distinguish malformed pages from no public releases',
      () async {
    Future<MusicArtistReleases> page(List<Object?> items, [Object? token]) {
      respond = (request) async => _json({
            'playlists': items,
            'continuation': token,
          }, request);
      return catalog.getArtistReleases(_channelId);
    }

    for (final rows in [
      [null],
      [
        {'title': 'Missing playlist identity'}
      ],
      [
        {'playlistId': 'PLalbum', 'title': ' '}
      ],
      [
        {'playlistId': 'nope', 'title': 'Invalid identity'}
      ],
    ]) {
      await expectLater(page(rows), throwsA(isA<MusicCatalogException>()));
    }
    await expectLater(
        page([], 'bad token'), throwsA(isA<MusicCatalogException>()));
    expect((await page([], 'next')).continuation, 'next');
    final incomplete = await page([null], 'more');
    expect(incomplete.continuation, 'more');
    expect(incomplete.sourceSignature, isNull);
    expect(
        () => catalog.getArtistReleases(_channelId, continuation: 'bad token'),
        throwsA(isA<MusicCatalogException>()));
    expect((await page([])).sourceSignature, isNotNull);
    final hidden = await page([
      {'playlistId': 'PLhidden', 'isListed': false},
      {'playlistId': 'RDmix', 'title': 'Radio'},
    ]);
    expect(hidden.releases, isEmpty);
    expect(hidden.sourceSignature, isNotNull);
    final partial = await page([
      null,
      {'playlistId': 'PLvalid', 'title': 'One'},
    ]);
    expect(partial.releases.single.id, 'PLvalid');
  });

  group('artist song search', () {
    test('pages the same artist and excludes same-titled tracks by another ID',
        () async {
      const other = 'UCaaaaaaaaaaaaaaaaaaaaaa';
      const later = 'aaaaaaaaaaa';
      final selected = await db.getCurrentlySelectedServer();
      respond = (request) async {
        expect(request.url.origin, 'https://invidious.example');
        expect(request.url.path, '/api/v1/channels/$_channelId/search');
        expect(request.url.queryParameters['q'], 'Test song');
        return _json(
            switch (request.url.queryParameters['page']) {
              '1' => [
                  _song(),
                  {..._song(id: 'bbbbbbbbbbb'), 'authorId': other},
                  _playlist(),
                ],
              '2' => [
                  _song(id: later),
                  {..._song(id: 'ccccccccccc'), 'authorId': null},
                ],
              '3' => [_playlist()],
              _ => [],
            },
            request);
      };
      final first = await catalog.searchArtistSongs(
          _channelId, ' Test song ', 1,
          expectedServer: selected);
      final second = await catalog.searchArtistSongs(_channelId, 'Test song', 2,
          expectedServer: selected);
      final filtered = await catalog.searchArtistSongs(
          _channelId, 'Test song', 3,
          expectedServer: selected);
      final last = await catalog.searchArtistSongs(_channelId, 'Test song', 4,
          expectedServer: selected);
      expect(first.songs.single.videoId, _songId);
      expect(second.songs.single.videoId, later);
      expect(first.sourceIds,
          ['songs:$_songId', 'songs:bbbbbbbbbbb', 'playlists:$_playlistId']);
      expect(second.sourceIds, ['songs:$later', 'songs:ccccccccccc']);
      expect(filtered.songs, isEmpty);
      expect(filtered.sourceIds, ['playlists:$_playlistId']);
      expect(filtered.hasMore, isTrue);
      expect(last.songs, isEmpty);
      expect(
          [first.hasMore, second.hasMore, last.hasMore], [true, true, false]);
    });

    test('cancellation and a changed instance reject a retired artist query',
        () async {
      final selected = await db.getCurrentlySelectedServer();
      var current = true;
      respond = (request) async {
        current = false;
        return _json([_song()], request);
      };
      await expectLater(
          catalog.searchArtistSongs(_channelId, 'Test song', 1,
              expectedServer: selected, isCurrent: () => current),
          throwsA(isA<MusicCatalogException>()));
      const other = Server(url: 'https://other.example');
      await db.upsertServer(other);
      await db.useServer(other);
      await expectLater(
          catalog.searchArtistSongs(_channelId, 'Test song', 2,
              expectedServer: selected),
          throwsA(isA<MusicCatalogException>()));
      await expectLater(
          catalog.getArtistReleases(_channelId,
              continuation: 'old-source-page', expectedServer: selected),
          throwsA(isA<MusicCatalogException>()));
      expect(requests, hasLength(1));
    });
  });

  group('stock Music search suggestions', () {
    test('uses the selected instance and preserves clean provider order',
        () async {
      const account = Server(
        url: 'https://music-instance.example',
        id: 'suggestions-account',
        customHeaders: {'X-Instance-Access': 'fixture-access'},
      );
      await db.upsertServer(account);
      await db.useServer(account);
      const query = 'Café & live';
      respond = (request) async => _json({
            'query': query,
            'suggestions': [
              '  Céline &amp; Friends ',
              'céline & friends',
              '  ',
              'https://example.com/watch?v=$_songId',
              'Café Live <Acoustic>',
            ],
          }, request);

      expect(await catalog.searchSuggestions(' $query '), [
        'Céline & Friends',
        'Café Live <Acoustic>',
      ]);
      final request = requests.single;
      expect(request.url.origin, account.url);
      expect(request.url.path, '/api/v1/search/suggestions');
      expect(request.url.queryParameters, {'q': query, 'local': 'true'});
      expect(request.headers['X-Instance-Access'], 'fixture-access');
    });

    test('never requests suggestions for blank text or a pasted address',
        () async {
      expect(await catalog.searchSuggestions('  '), isEmpty);
      expect(await catalog.searchSuggestions('https://local-instance:3000/api'),
          isEmpty);
      expect(requests, isEmpty);
    });

    test('ignores suggestions for a different echoed query', () async {
      respond = (request) async => _json({
            'query': 'old query',
            'suggestions': ['old result'],
          }, request);

      expect(await catalog.searchSuggestions('new query'), isEmpty);
      expect(requests, hasLength(1));
    });

    test('discards a delayed response when the selected instance changes',
        () async {
      respond = (request) async {
        const other = Server(url: 'https://other.example');
        await db.upsertServer(other);
        await db.useServer(other);
        return _json({
          'query': 'music',
          'suggestions': ['old instance result'],
        }, request);
      };

      await expectLater(catalog.searchSuggestions('music'),
          throwsA(isA<MusicCatalogException>()));
      expect(requests.single.url.origin, 'https://invidious.example');
    });

    test('a cancelled request does not retry after a rate limit', () async {
      var current = true;
      catalog = InvidiousMusicCatalogService(
          api: Service(
              httpClient: client,
              wait: (_) async {
                current = false;
              }));
      respond = (request) async => http.Response('Rate limited', 429,
          request: request, headers: {'retry-after': '1'});

      await expectLater(
          catalog.searchSuggestions('music', isCurrent: () => current),
          throwsA(isA<MusicCatalogException>()));
      expect(requests, hasLength(1));
      expect(current, isFalse);
    });

    test('does not follow a redirect off the selected instance', () async {
      respond =
          (request) async => http.Response('', 302, request: request, headers: {
                'location':
                    'https://other.example/api/v1/search/suggestions?q=music',
              });

      await expectLater(catalog.searchSuggestions('music'),
          throwsA(isA<InvidiousServiceError>()));
      expect(requests.single.url.origin, 'https://invidious.example');
    });

    test('logs and status errors redact the query and provider messages',
        () async {
      const query = 'test-private-prefix & live';
      const providerMessage = 'test-private-provider-detail';
      final originalLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      addTearDown(() => Logger.root.level = originalLevel);
      final logs = <LogRecord>[];
      final subscription = Logger.root.onRecord.listen(logs.add);
      addTearDown(subscription.cancel);

      respond = (request) async => requests.length == 1
          ? http.Response('', 302, request: request, headers: {
              'location': '/redirect/${Uri.encodeComponent(query)}',
            })
          : http.Response(jsonEncode({'error': '$providerMessage $query'}), 503,
              request: request, headers: {'content-type': 'application/json'});

      await expectLater(
          catalog.searchSuggestions(query),
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'status', 503)
              .having((error) => error.errorCode, 'provider code', isNull)
              .having((error) => error.message, 'message',
                  'Request failed with HTTP 503')));
      expect(requests, hasLength(2));
      final logged =
          logs.map((log) => '${log.message} ${log.error}').join('\n');
      expect(logged, contains('$urlSearchSuggestions, status: 503'));
      expect(logged, isNot(contains('test-private-prefix')));
      expect(logged, isNot(contains(providerMessage)));
    });

    test('transport failures cannot expose the suggestion request URL',
        () async {
      respond = (request) async =>
          throw http.ClientException('test diagnostic', request.url);
      await expectLater(
          catalog.searchSuggestions('test-private-prefix'),
          throwsA(isA<InvidiousServiceError>().having((error) => error.message,
              'message', 'Search suggestions are unavailable.')));
    });
  });

  group('finding the playing song’s music video', () {
    test('an already playing official video reuses its admitted media',
        () async {
      final song = await _playingSong(artTrack: false);
      final result = await catalog.findMusicVideo(song, isCurrent: () => true);
      expect(result?.videoId, _songId);
      expect(result?.formatStreams?.single.url, song.formatStreams!.single.url);
      expect(result?.playbackConnection, same(song.playbackConnection));
      expect(requests, isEmpty);
    });

    test('a saved display title can recover the official video for the same ID',
        () async {
      final song = (await _playingSong(artTrack: false))
          .copyWith(title: 'Test song', author: 'Test artist');
      respond = (request) async => _json(
          request.url.path == '/api/v1/search'
              ? [
                  for (var i = 1; i <= 3; i++)
                    _musicVideo(_discoveryId(i), title: 'Test song'),
                  _musicVideo(_songId),
                ]
              : _musicVideo(_songId, playable: true),
          request);
      final result = await catalog.findMusicVideo(song, isCurrent: () => true);
      expect(result?.videoId, _songId);
      expect(result?.title, contains('Official Music Video'));
      expect(requests.map((request) => request.url.path),
          ['/api/v1/search', '/api/v1/videos/$_songId']);
    });

    test('art track finds a playable official upload on the active instance',
        () async {
      await db.saveSetting(SettingsValue(dearrowSettingName, 'true'));
      final selector = BackendSelector('ROUTE', const [
        BackendOption('saved', 'Saved'),
        BackendOption('playing', 'Playing'),
      ]);
      final selected = selector.withSelection(
          await db.getCurrentlySelectedServer(), 'saved');
      await db.upsertServer(selected);
      final connection = BackendPlayback.manual(selected, 'playing');
      final song = (await _playingSong()).copyWith(
          playbackConnection: connection, backendPlayback: connection);
      final alternate = _discoveryId(1);
      respond = (request) async {
        expect(request.url.origin, 'https://invidious.example');
        expect(request.headers['Cookie'], 'ROUTE=playing');
        if (request.url.path == '/api/v1/search') {
          final query = request.url.queryParameters['q']!.toLowerCase();
          expect(query, contains('test artist'));
          expect(query, contains('test song'));
          return _json([_musicVideo(alternate)..remove('genre')], request);
        }
        expect(request.url.path, '/api/v1/videos/$alternate');
        return _json(_musicVideo(alternate, playable: true), request);
      };
      final result = await catalog.findMusicVideo(song, isCurrent: () => true);
      expect(result?.videoId, alternate);
      expect(result?.formatStreams?.single.url, contains('id=$alternate'));
      expect(result?.playbackConnection, same(connection));
      expect(requests.map((request) => request.url.path),
          ['/api/v1/search', '/api/v1/videos/$alternate']);
    });

    for (final playable in [false, true]) {
      test('temporary video detail failure with later match: $playable',
          () async {
        final song = await _playingSong();
        final first = _discoveryId(1);
        final second = _discoveryId(2);
        respond = (request) async {
          if (request.url.path == '/api/v1/search') {
            return _json([_musicVideo(first), _musicVideo(second)], request);
          }
          if (request.url.pathSegments.last == first) {
            return http.Response('Unavailable', 503, request: request);
          }
          return _json(_musicVideo(second, playable: playable), request);
        };
        final lookup = catalog.findMusicVideo(song, isCurrent: () => true);
        if (playable) {
          expect((await lookup)?.videoId, second);
        } else {
          await expectLater(
              lookup,
              throwsA(isA<InvidiousServiceError>()
                  .having((error) => error.statusCode, 'status', 503)));
        }
        expect(requests.last.url.path, '/api/v1/videos/$second');
      });
    }

    test('rejects lookalikes, lyric videos, static artwork and missing media',
        () async {
      final song = await _playingSong();
      final unplayable = _discoveryId(5);
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json([
            _musicVideo(_songId,
                title: 'Test song', author: 'Test artist - Topic'),
            _musicVideo(_discoveryId(1),
                title: 'Test artist - Test song (Official Lyric Video)'),
            _musicVideo(_discoveryId(2),
                title: 'Test artist - Another song (Official Music Video)'),
            _musicVideo(_discoveryId(3),
                author: 'Unofficial fan uploads',
                authorId: 'UC1111111111111111111111'),
            _musicVideo(_discoveryId(4),
                title: 'Test artist - Test song (Official Audio)'),
            _musicVideo(unplayable),
          ], request);
        }
        final id = request.url.pathSegments.last;
        return _json(_musicVideo(id, playable: id != unplayable), request);
      };
      expect(await catalog.findMusicVideo(song, isCurrent: () => true), isNull);
      expect(requests.map((request) => request.url.path),
          ['/api/v1/search', '/api/v1/videos/$unplayable']);
    });

    test('a track change while searching discards results before detail lookup',
        () async {
      final song = await _playingSong();
      final started = Completer<void>();
      final resume = Completer<void>();
      var current = true;
      respond = (request) async {
        started.complete();
        await resume.future;
        return _json([_musicVideo(_discoveryId(1))], request);
      };
      final pending = catalog.findMusicVideo(song, isCurrent: () => current);
      await started.future;
      current = false;
      resume.complete();
      expect(
          await pending.onError((error, stackTrace) => null,
              test: (error) =>
                  error is MusicCatalogException || error is StateError),
          isNull);
      expect(requests.map((request) => request.url.path), ['/api/v1/search']);
    });

    for (final (reason, mismatch) in [
      ('different duration', {'lengthSeconds': 215}),
      ('missing duration', {'lengthSeconds': 0}),
      (
        'different song',
        {'title': 'Test artist - Another song (Official Music Video)'}
      ),
    ]) {
      test('rejects candidate whose full detail shows $reason', () async {
        final song = await _playingSong();
        final id = _discoveryId(1);
        respond = (request) async => _json(
            request.url.path == '/api/v1/search'
                ? [_musicVideo(id)]
                : {..._musicVideo(id, playable: true), ...mismatch},
            request);
        expect(
            await catalog.findMusicVideo(song, isCurrent: () => true), isNull);
        expect(requests.map((request) => request.url.path),
            ['/api/v1/search', '/api/v1/videos/$id']);
      });
    }

    test('multiple matching but unavailable uploads have a bounded lookup',
        () async {
      final song = await _playingSong();
      respond = (request) async => _json(
          request.url.path == '/api/v1/search'
              ? [for (var i = 0; i < 25; i++) _musicVideo(_discoveryId(i))]
              : _musicVideo(request.url.pathSegments.last),
          request);
      expect(await catalog.findMusicVideo(song, isCurrent: () => true), isNull);
      expect(requests.where((request) => request.url.path == '/api/v1/search'),
          hasLength(1));
      final details = requests
          .where((request) => request.url.path.startsWith('/api/v1/videos/'));
      expect(details.length, inInclusiveRange(1, 3));
    });

    test('download-only and inactive connections cannot start a lookup',
        () async {
      final song = await _playingSong();
      expect(
          await catalog.findMusicVideo(
              song.copyWith(downloadPlaybackOnly: true),
              isCurrent: () => true),
          isNull);
      final other = await db.createProfile('Other listener');
      await db.useProfile(other.id);
      await db.upsertServer(
          Server(profileId: other.id, url: 'https://invidious.example'));
      expect(await catalog.findMusicVideo(song, isCurrent: () => true), isNull);
      expect(requests, isEmpty);
    });
  });

  test('a configured instance prefix is stripped only for its own origin', () {
    const selected = 'https://selected.example/path/instance/';
    final images = [
      for (final url in [
        '${selected}vi/$_songId/mqdefault.jpg?session=sample',
        '/path/instance/vi_webp/$_songId/hqdefault.webp',
        'https://old.example/path/instance/vi/$_songId/maxres.jpg',
        'https://old.example/extras/vi/$_songId/0.jpg',
        '/path/instance/../instance/vi/$_songId/default.jpg',
        'https://selected.example:8123/path/instance/vi/$_songId/1.jpg',
      ])
        ImageObject(null, url, 320, 180)
    ];
    expect(
        stockSongThumbnails(_songId, images, instanceUrl: selected)
            .map((i) => i.url),
        ['/vi/$_songId/mqdefault.jpg', '/vi/$_songId/hqdefault.jpg']);
  });

  test('search and song playback reuse only the current profile’s saved covers',
      () async {
    const cover = 'https://lh3.googleusercontent.com/verified-album-cover';
    final owner = MusicLibraryService.forProfile(db, db.profileId);
    await owner.save(MusicLibraryEntry(
      kind: MusicLibraryKind.song,
      id: _songId,
      title: 'Saved song',
      thumbnails: [ImageObject(null, cover, 320, 320)],
    ));
    respond = (request) async => _json(
        request.url.path == '/api/v1/search'
            ? [_song(), _discoveryVideo(1)]
            : _song(),
        request);
    final fromSearch = await catalog.searchSongs('two songs');
    expect(fromSearch.first.thumbnails.single.url, cover);
    expect(fromSearch.last.thumbnails, isEmpty);
    expect(fromSearch.last.videoThumbnails, isNotEmpty);
    final fromPlayback = await catalog.getSong(_songId);
    expect(fromPlayback.toVideo().musicMetadata!.thumbnails.single.url, cover);
    final cached = owner.coversBySongId;
    expect(owner.coversBySongId, same(cached));

    final other = await db.createProfile('Another listener');
    await db.useProfile(other.id);
    await db.upsertServer(
        Server(profileId: other.id, url: 'https://invidious.example'));
    expect((await catalog.searchSongs('two songs')).first.thumbnails, isEmpty);
    expect(cached[_songId]!.single.url, cover);

    await owner.remove(MusicLibraryKind.song, _songId);
    expect(owner.coversBySongId, isEmpty);
    expect(requests.map((request) => request.url.path), [
      '/api/v1/search',
      '/api/v1/videos/$_songId',
      '/api/v1/search',
    ]);
  });

  test('saved details use only selected-instance metadata and safe artwork',
      () async {
    await db.saveSetting(SettingsValue(dearrowSettingName, 'true'));
    await db.saveFilter(VideoFilter(value: 'Test song')..hideFromFeed = true);
    final missing = _discoveryId(1);
    final private = _discoveryId(2);
    final results = <String, MusicLibraryEntry?>{};
    respond = (request) async {
      expect(request.url.origin, 'https://invidious.example');
      switch (request.url.path) {
        case '/api/v1/videos/$_songId':
          return _json({
            ..._song(),
            'genre': 'People & Blogs',
            'videoThumbnails': [
              {
                'url':
                    'https://i.ytimg.com/vi/$_songId/mqdefault.jpg?sig=sample',
                'width': 320,
                'height': 180,
              },
              {
                'url': '/vi/$_songId/hqdefault.jpg?sig=sample',
                'width': 480,
                'height': 360,
              },
              {
                'url':
                    'https://invidious.example/vi/$missing/maxresdefault.jpg',
                'width': 900,
                'height': 600,
              },
            ],
            'hlsUrl': 'https://media.example/live.m3u8?sig=sample',
            'recommendedVideos': [_discoveryVideo(3)],
          }, request);
        case final path when path == '/api/v1/videos/$missing':
          return http.Response('Unavailable', 404, request: request);
        case final path when path == '/api/v1/videos/$private':
          return _json({
            ..._discoveryVideo(2),
            'title': '[Private video]',
          }, request);
        default:
          fail('Unexpected repair request: ${request.url.path}');
      }
    };

    await catalog.loadSavedSongDetails([missing, private, _songId, _songId],
        isCurrent: () => true,
        onResult: (id, details) async {
          results[id] = details;
        });

    expect(results.keys, [missing, private, _songId]);
    expect(results[missing], isNull);
    expect(results[private], isNull);
    final details = results[_songId]!;
    expect(details.title, 'Test song');
    expect(details.subtitle, 'Test artist');
    expect(
        details.toVideo().musicMetadata!.artistCredits.single.id, _channelId);
    expect(details.durationSeconds, 212);
    expect(details.toVideo().hlsUrl, isNull);
    expect(details.usesVideoThumbnails, isTrue);
    expect(details.coverThumbnails, isEmpty);
    expect(details.displayThumbnails.map((image) => image.url),
        details.thumbnails.map((image) => image.url));
    expect(details.thumbnails.map((image) => image.url), [
      '/vi/$_songId/mqdefault.jpg',
      '/vi/$_songId/hqdefault.jpg',
    ]);
    expect(requests.map((request) => request.url.path), [
      '/api/v1/videos/$missing',
      '/api/v1/videos/$private',
      '/api/v1/videos/$_songId',
    ]);
  });

  test(
      'stock discovery distinguishes Art Track images from upload posters without extra requests',
      () async {
    const description = 'Provided to YouTube by Example Distributor\n\n'
        'Test song · Artist · Guest\n\nExample Album\n\n℗ 2020 Example\n\nAuto-generated by YouTube.';
    final images = [
      for (final name in ['2', 'maxresdefault'])
        {
          'url': 'https://i.ytimg.com/vi/$_songId/$name.jpg?token=sample',
          'width': 480,
          'height': 360
        },
      for (final url in [
        '/vi/00000000000/default.jpg',
        '/api/v1/getThumbnail?videoID=$_songId',
        'https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=$_songId',
        'https://fan:secret@elsewhere.example/vi/$_songId/mqdefault.jpg',
        '/vi/$_songId/unrecognized.jpg',
      ])
        {'url': url, 'width': 1280, 'height': 720}
    ];
    final brief = {..._song(), 'author': 'Artist', 'videoThumbnails': images};
    final detail = {
      ...brief,
      'genre': 'Music',
      'author': 'Artist - Topic',
      'authorId': _channelId,
      'description': description
    };
    respond = (r) async =>
        _json(r.url.path == '/api/v1/search' ? [brief] : detail, r);
    final ordinary = (await catalog.searchSongs('Song')).single;
    expect(ordinary.isArtTrack, isFalse);
    expect(ordinary.displayThumbnails.map((i) => i.url),
        ['/vi/$_songId/2.jpg', '/vi/$_songId/maxresdefault.jpg']);
    final recording = await catalog.getSong(_songId);
    expect(recording.isArtTrack, isTrue);
    expect(recording.albumTitle, 'Example Album');
    expect(recording.artists, ['Artist', 'Guest']);
    expect(
        recording.artistCredits.map((credit) => credit.id), [_channelId, null]);
    expect(recording.toVideo().author, 'Artist - Topic');
    expect(recording.toVideo().authorId, _channelId);
    expect(recording.displayThumbnails.map((image) => image.url),
        ['/vi/$_songId/maxresdefault.jpg', '/vi/$_songId/2.jpg']);
    final bookmark = MusicLibraryEntry.song(recording.toVideo());
    expect(bookmark.artistCredits.map((credit) => credit.name),
        ['Artist', 'Guest']);
    expect(bookmark.coverThumbnails, isEmpty);
    expect(MusicLibraryEntry.tryParse(bookmark.toJson())!.isArtTrack, isTrue);
    expect(requests.map((r) => r.url.path),
        ['/api/v1/search', '/api/v1/videos/$_songId']);
    for (final partial in [
      {...detail, 'genre': 'People & Blogs'},
      {...detail, 'author': 'Artist VEVO'},
      {...detail, 'description': 'Auto-generated by YouTube.'},
      {...detail, 'description': 'Provided to YouTube by Example\nDescription'},
      {...detail, 'liveNow': true},
    ]) {
      expect(Video.fromJson(partial).isStockArtTrack, isFalse);
    }
    for (final altered in [
      description.replaceAll('Test song · Artist', 'Unrelated song · Artist'),
      description.replaceAll('Example Album', 'Line one\nLine two'),
      description.replaceAll('℗ 2020 Example', 'Released by a fan'),
    ]) {
      final classified = Video.fromJson({...detail, 'description': altered});
      expect(classified.isStockArtTrack, isTrue);
      expect(classified.stockArtTrackAlbum, isNull);
      expect(classified.stockArtTrackCredits, isEmpty);
    }
    final ambiguous = Video.fromJson({
      ...detail,
      'description': description.replaceFirst(' · Guest', ' · Artist'),
    });
    expect(ambiguous.stockArtTrackCredits.map((credit) => credit.id),
        [null, null]);
  });

  test('saved details stop reporting and requesting after cancellation',
      () async {
    var current = true;
    respond = (request) async {
      current = false;
      return _json(_song(), request);
    };
    await catalog.loadSavedSongDetails([_songId, _discoveryId(1)],
        isCurrent: () => current,
        onResult: (id, details) async => fail('Reported a cancelled result'));
    expect(requests.single.url.path, '/api/v1/videos/$_songId');
  });

  for (final status in [429, 500]) {
    for (final cancelled in [false, true]) {
      test('NerdVPN saved details handle $status with cancellation=$cancelled',
          () async {
        const account = Server(
          url: 'https://invidious.nerdvpn.de',
          id: 'music-account',
          customHeaders: {'X-Instance-Access': 'fixture-access'},
        );
        await db.upsertServer(account);
        await db.useServer(account);
        var current = true;
        var waits = 0;
        catalog = InvidiousMusicCatalogService(
            api: Service(
                httpClient: client,
                wait: (delay) async {
                  expect(delay, const Duration(seconds: 1));
                  waits++;
                  if (cancelled) current = false;
                }));
        final results = <MusicLibraryEntry?>[];
        respond = (request) async {
          expect(request.url.origin, account.url);
          expect(request.headers['X-Instance-Access'], 'fixture-access');
          expect(request.url.path, '/api/v1/videos/$_songId');
          if (requests.length == 1) {
            return http.Response(
              jsonEncode({
                'error': status == 500
                    ? 'This backend is still starting and not yet available. '
                        'Please wait for a short time or use another backend.'
                    : 'Rate limited',
              }),
              status,
              request: request,
              headers: {
                'content-type': 'application/json',
                'retry-after': '1',
              },
            );
          }
          return _json(_song(), request);
        };

        Future<void> load() => catalog.loadSavedSongDetails([_songId],
            isCurrent: () => current,
            onResult: (_, details) async => results.add(details));
        if (status == 429) {
          await expectLater(
              load(),
              throwsA(isA<InvidiousServiceError>()
                  .having((e) => e.statusCode, 'server status', 429)));
          expect(waits, 0);
          expect(requests, hasLength(1));
          expect(results, isEmpty);
          current = !cancelled;
          await load();
          expect(waits, 0);
        } else {
          await load();
          expect(waits, 1);
        }
        if (cancelled) {
          expect(requests, hasLength(1));
          expect(results, isEmpty);
        } else {
          expect(requests, hasLength(2));
          expect(requests.last.url, requests.first.url);
          expect(requests.last.headers, requests.first.headers);
          expect(results.single?.title, 'Test song');
        }
      });
    }
  }

  test('saved details stop at a server cooldown with prior results intact',
      () async {
    final results = <String>[];
    respond = (request) async => request.url.path == '/api/v1/videos/$_songId'
        ? _json(_song(), request)
        : http.Response('Cooldown', 429, request: request);

    await expectLater(
        catalog.loadSavedSongDetails(
            [_songId, _discoveryId(1), _discoveryId(2)],
            isCurrent: () => true, onResult: (id, _) async => results.add(id)),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.isRateLimited, 'rate limited', isTrue)));
    expect(results, [_songId]);
    expect(requests.map((request) => request.url.path), [
      '/api/v1/videos/$_songId',
      '/api/v1/videos/${_discoveryId(1)}',
    ]);
  });

  test('saved details pass one item failure and stop at a repeated 500',
      () async {
    final results = <String, MusicLibraryEntry?>{};
    respond = (request) async => request.url.path.endsWith(_songId)
        ? _json(_song(), request)
        : http.Response('{"error":"Could not load video"}', 500,
            request: request);
    final first = _discoveryId(1);
    final second = _discoveryId(2);
    final third = _discoveryId(3);

    await expectLater(
        catalog.loadSavedSongDetails(
            [first, _songId, second, third, _discoveryId(4)],
            isCurrent: () => true,
            onResult: (id, details) async => results[id] = details),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.statusCode, 'status code', 500)));
    expect(results.keys, [first, _songId, second]);
    expect(results[first], isNull);
    expect(results[_songId]?.title, 'Test song');
    expect(results[second], isNull);
    expect(requests.map((request) => request.url.pathSegments.last),
        [first, _songId, second, third]);
  });

  test('song conversion retains uploader identity independently of artist text',
      () async {
    respond = (request) async => _json([
          {
            ..._song(),
            'author': null,
            'authorId': '/channel/$_channelId',
            'authorUrl': '/@MixedCase?ignored=private',
          }
        ], request);

    final track = (await catalog.searchSongs('song')).single;
    expect(track.artists, isEmpty);
    expect(track.artistLinks, isEmpty);
    expect(track.uploaderChannelId, _channelId);
    expect(track.toVideo().authorId, _channelId);
    expect(track.toVideo().authorUrl, '/@mixedcase');
  });

  test('song search accepts canonical uploader URLs and legacy bare IDs',
      () async {
    respond = (request) async => _json([
          {
            ..._song(),
            'authorId': null,
            'authorUrl': 'https://music.youtube.com/channel/$_channelId',
          },
          {
            ..._discoveryVideo(1),
            'authorId': null,
            'authorUrl': _channelId,
          },
          {
            ..._discoveryVideo(2),
            'authorId': null,
            'authorUrl': 'https://www.example.com/channel/$_channelId',
          },
        ], request);

    final tracks = await catalog.searchSongs('song');
    expect(tracks.map((track) => track.uploaderChannelId),
        [_channelId, _channelId, null]);
    expect(
        tracks
            .map((track) => track.musicMetadata.artistCredits.firstOrNull?.id),
        [_channelId, _channelId, null]);
    final restored =
        MusicMetadata.fromJson(tracks.first.musicMetadata.toJson());
    expect(restored.artistCredits.single.inferredFromUploader, isTrue);
    expect(
        RecommendationCandidate.fromMusicVideo(
                tracks.first.toVideo().copyWith(musicMetadata: restored))
            .creatorKey,
        'uploader:$_channelId');
    final bookmark = MusicLibraryEntry.song(tracks.first.toVideo());
    expect(
        MusicLibraryEntry.tryParse(bookmark.toJson())!
            .artistCredits
            .single
            .inferredFromUploader,
        isTrue);
    expect(requests.map((request) => request.url.path), ['/api/v1/search']);
  });

  test('unimplemented catalog methods fail without a network fallback',
      () async {
    final contract = _UnimplementedCatalog();
    for (final request in <Future<Object> Function()>[
      () => contract.searchSongs('song'),
      () => contract.searchArtists('artist'),
      () => contract.searchPlaylists('playlist'),
      contract.getTrendingSongs,
      contract.getDiscoverySongs,
      () => contract.getMoreDiscoverySongs(
          page: 2,
          excludeVideoIds: const {},
          isCurrent: () => true,
          onNextPage: (_) {},
          onInstanceFailure: (_) {},
          onPartialResults: (_) {}),
      () => contract.getGenreSongs('pop'),
      () => contract.getSong(_songId),
      () => contract.getArtist(_channelId),
      () => contract.getPlaylist(_playlistId),
    ]) {
      await expectLater(request(), throwsA(isA<MusicCatalogUnsupported>()));
    }
    expect(requests, isEmpty);
  });

  test('music discovery never presents the ambiguous trending feed as songs',
      () async {
    // Current Invidious versions route type=Music to general livestreams.
    // Even a nonempty, well-formed response cannot establish a music feed.
    respond = (request) async => _json([
          {..._song(), 'title': 'Cricket livestream', 'liveNow': true},
        ], request);

    await expectLater(
        catalog.getTrendingSongs(), throwsA(isA<MusicCatalogUnsupported>()));
    expect(requests, isEmpty);
  });

  test('discovery displays verified results while a later batch is held',
      () async {
    final laterBatchStarted = Completer<void>();
    final releaseLaterBatch = Completer<void>();
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json([
          for (var index = 0; index < 4; index++) _discoveryVideo(index),
        ], request);
      }
      final index = int.parse(request.url.pathSegments.last.substring(10));
      if (index >= 2) {
        if (!laterBatchStarted.isCompleted) laterBatchStarted.complete();
        await releaseLaterBatch.future;
      }
      return _json(
          _discoveryVideo(index, genre: index == 1 ? 'Sports' : 'Music'),
          request);
    };

    final snapshots = <List<MusicTrack>>[];
    final loading = catalog.getDiscoverySongs(onPartialResults: snapshots.add);
    try {
      await laterBatchStarted.future;
      expect(snapshots, hasLength(1));
      expect(snapshots.single.map((song) => song.videoId), [_discoveryId(0)]);
      expect(() => snapshots.single.clear(), throwsUnsupportedError);
    } finally {
      releaseLaterBatch.complete();
    }

    final completed = await loading;
    expect(completed.map((song) => song.videoId),
        [_discoveryId(0), _discoveryId(2), _discoveryId(3)]);
    expect(snapshots, hasLength(3));
    expect(snapshots.first.map((song) => song.videoId), [_discoveryId(0)]);
    expect(snapshots.last, completed);
    expect(requests, hasLength(5));
  });

  test('discovery verifies full categories, never search labels or credits',
      () async {
    final details = [
      _discoveryVideo(0),
      {
        ..._discoveryVideo(1, genre: 'Sports'),
        'musicTracks': [
          {'song': 'Background song', 'artist': 'Singer'}
        ],
      },
      {
        ..._discoveryVideo(2, genre: null),
        'musicTracks': [
          {'song': 'Credited song'}
        ],
      },
      {..._discoveryVideo(3), 'liveNow': true},
      {..._discoveryVideo(4), 'isUpcoming': true},
      {..._discoveryVideo(5), 'videoId': _songId},
      {..._discoveryVideo(6), 'title': <String>[]},
      _discoveryVideo(7, genre: '  mUsIc  '),
    ];
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        expect(request.url.queryParameters['q'], 'official audio');
        expect(request.url.queryParameters['type'], 'video');
        return _json(
            [for (var index = 0; index < 8; index++) _discoveryVideo(index)],
            request);
      }
      final id = request.url.pathSegments.last;
      return _json(details[int.parse(id.substring(10))], request);
    };

    final songs = await catalog.getDiscoverySongs();
    expect(
        songs.map((song) => song.videoId), [_discoveryId(0), _discoveryId(7)]);
    expect(songs.every((song) => song.playbackVideo == null), isTrue);
    expect(requests, hasLength(9));
    expect(requests.every((request) => request.url.host == 'invidious.example'),
        isTrue);
  });

  for (final (origin, genre, title, category, acceptsMissingCategory) in [
    (
      'https://yt.chocolatemoo53.com',
      null,
      'Test Artist - Sunrise (Official Music Video)',
      '',
      true,
    ),
    (
      'https://eu.yt.chocolatemoo53.com',
      'jazz',
      'Test Artist - Blue Note (Official Audio)',
      null,
      true,
    ),
    (
      'https://yt.chocolatemoo53.com',
      'pop',
      'Test Artist - Drive (Official Music Video)',
      '',
      true,
    ),
    (
      'https://yt.chocolatemoo53.com.example',
      null,
      'Test Artist - Sunrise (Official Music Video)',
      '',
      false,
    ),
  ]) {
    test(
        'Discover checks missing categories on $origin for ${genre ?? 'For You'}',
        () async {
      final instance = Server(url: origin);
      await db.upsertServer(instance);
      await db.useServer(instance);
      final searchRows = [
        for (var index = 0; index < 7; index++)
          {
            ..._discoveryVideo(index, genre: null),
            'title': title,
            'authorVerified': index != 2,
          },
      ];
      respond = (request) async {
        expect(request.url.origin, origin);
        if (request.url.path == '/api/v1/search') {
          expect(request.url.queryParameters['q'],
              genre == null ? 'official audio' : '$genre music');
          return _json(searchRows, request);
        }
        final index = int.parse(request.url.pathSegments.last.substring(10));
        return _json({
          ..._discoveryVideo(index,
              genre: switch (index) {
                1 => 'Entertainment',
                5 => 'Music',
                _ => category,
              }),
          'title': index == 4 || index == 6 ? 'Ordinary upload' : title,
          if (index == 3) 'authorId': 'UC0123456789012345678902',
          if (index == 6) 'authorVerified': true,
          if (index == 4) 'description': 'A background song plays at 00:48.',
        }, request);
      };

      final tracks = genre == null
          ? await catalog.getDiscoverySongs()
          : await catalog.getGenreSongs(genre);

      expect(tracks.map((track) => track.videoId), [
        if (acceptsMissingCategory) _discoveryId(0),
        _discoveryId(5),
      ]);
      expect(tracks.every((track) => track.playbackVideo == null), isTrue);
    });
  }

  group('ChocolateMoo Discover recovery', () {
    const instance = Server(url: 'https://yt.chocolatemoo53.com');

    setUp(() async {
      await db.upsertServer(instance);
      await db.useServer(instance);
    });

    test('uses verified details when search uploader evidence differs',
        () async {
      const title = 'Test Artist - Sunrise (Official Music Video)';
      const detailsAuthor = 'UC0123456789012345678902';
      respond = (request) async {
        expect(request.url.origin, instance.url);
        if (request.url.path == '/api/v1/search') {
          return _json([
            for (final index in [0, 1, 2, 3])
              {
                ..._discoveryVideo(index, genre: null),
                'title': title,
                'authorVerified': index != 0,
              }
          ], request);
        }
        expect(request.url.path, startsWith('/api/v1/videos/'));
        final index = int.parse(request.url.pathSegments.last.substring(10));
        return _json({
          ..._discoveryVideo(index, genre: index == 2 ? 'Sports' : ''),
          'title': title,
          'authorId': index == 0 ? _channelId : detailsAuthor,
          'authorVerified': index != 3,
        }, request);
      };

      final tracks = await catalog.getDiscoverySongs();

      expect(tracks.map((track) => track.videoId),
          unorderedEquals([_discoveryId(0), _discoveryId(1)]));
      expect(requests, hasLength(5));
    });

    test('checks further genre candidates after one failed video detail',
        () async {
      respond = (request) async {
        expect(request.url.origin, instance.url);
        if (request.url.path == '/api/v1/search') {
          expect(request.url.queryParameters['q'], 'jazz music');
          return _json([
            for (var index = 0; index < 8; index++) _discoveryVideo(index),
          ], request);
        }
        expect(request.url.path, startsWith('/api/v1/videos/'));
        final index = int.parse(request.url.pathSegments.last.substring(10));
        if (index == 1) {
          return http.Response('{"error":"Could not retrieve video"}', 500,
              headers: {'content-type': 'application/json'}, request: request);
        }
        return _json(_genreVideo(index, genre: index == 5 ? 'Music' : 'Sports'),
            request);
      };

      final tracks = await catalog.getGenreSongs('jazz');

      expect(tracks.single.videoId, _discoveryId(5));
      expect(requests.map((request) => request.url.path), [
        '/api/v1/search',
        for (var index = 0; index < 8; index++)
          '/api/v1/videos/${_discoveryId(index)}',
      ]);
    });

    for (final status in [200, 500]) {
      test('For You uses same-instance charts after search HTTP $status',
          () async {
        final chartId = musicCharts.first.playlistId;
        final cache = MusicDiscoverCache.forProfile(db, db.profileId,
            source: db.getAccount(instance.accountId)!,
            country: db.getSettings(browsingCountry)?.value ?? 'US',
            filters: MusicDiscoverCache.filterFingerprint(db),
            proxy: NetworkProxy.instance.config);
        await cache.writeChart(
            chartId,
            const [
              MusicTrack(videoId: _songId, title: 'Cached', isListed: true),
            ],
            isCurrent: () => true);
        respond = (request) async {
          expect(request.url.origin, instance.url);
          if (request.url.path == '/api/v1/search') {
            expect(request.url.queryParameters['q'], 'official audio');
            return status == 200
                ? _json([], request)
                : http.Response('{"error":"Search unavailable"}', status,
                    headers: {'content-type': 'application/json'},
                    request: request);
          }
          expect(request.url.path, '/api/v1/playlists/$chartId');
          return _json({
            ..._playlist(songs: [
              {..._discoveryVideo(0), 'isListed': true},
              {..._discoveryVideo(1), 'isListed': true},
              {..._discoveryVideo(2), 'isListed': false},
            ]),
            'playlistId': chartId,
          }, request);
        };

        final tracks =
            await catalog.getDiscoverySongs(excludeVideoIds: {_discoveryId(0)});

        expect(tracks.single.videoId, _discoveryId(1));
        expect(tracks.single.playlistIndex, isNull);
        expect(cache.readChart(chartId)!.single.videoId, _songId);
        expect(requests.map((request) => request.url.path),
            ['/api/v1/search', '/api/v1/playlists/$chartId']);
      });
    }

    test('interest search pages advance through filtered rows and wrap at end',
        () async {
      final nextPages = <int>[];
      respond = (request) async {
        expect(request.url.origin, instance.url);
        expect(request.url.path, '/api/v1/search');
        expect(request.url.queryParameters['q'], 'marimba music');
        expect(request.url.queryParameters['type'], 'video');
        final page = request.url.queryParameters['page'];
        return _json(page == '2' ? [_discoveryVideo(0)] : [], request);
      };

      for (final page in [2, 3]) {
        final songs = await catalog.getInterestSongs('marimba',
            page: page,
            excludeVideoIds: {_discoveryId(0)},
            onNextPage: nextPages.add);
        expect(songs, isEmpty);
      }
      expect(requests.map((request) => request.url.queryParameters['page']),
          ['2', '3']);
      expect(nextPages, [3, 1]);
    });

    test('empty artist and genre searches stay specific to their query',
        () async {
      respond = (request) async {
        expect(request.url.path, '/api/v1/search');
        return _json([], request);
      };

      expect(await catalog.getDiscoverySongs(artist: 'Test artist'), isEmpty);
      expect(await catalog.getGenreSongs('jazz'), isEmpty);
      expect(await catalog.getInterestSongs('prog metal'), isEmpty);
      expect(requests.map((request) => request.url.queryParameters['q']),
          ['Test artist official audio', 'jazz music', 'prog metal music']);
    });

    for (final status in [401, 429]) {
      test('For You does not bypass HTTP $status with charts', () async {
        respond = (request) async {
          expect(request.url.path, '/api/v1/search');
          return http.Response('{"error":"Search unavailable"}', status,
              headers: {'content-type': 'application/json'}, request: request);
        };

        await expectLater(
            catalog.getDiscoverySongs(),
            throwsA(isA<InvidiousServiceError>()
                .having((error) => error.statusCode, 'statusCode', status)));
        expect(requests, isNotEmpty);
      });
    }
  });

  for (final interest in [true, false]) {
    test(
        '${interest ? 'interest' : 'discovery'} suggestions skip collections and fill from the same page',
        () async {
      final compilation = {..._discoveryVideo(0), 'title': 'Jazz Compilation'};
      final session = {
        ..._discoveryVideo(1),
        'title': 'Evening Session',
        'lengthSeconds': 1800,
      };
      final single = {
        ..._discoveryVideo(2),
        'title': 'River Crossing (Extended Mix)',
        'lengthSeconds': 600,
      };
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json([compilation, session, single], request);
        }
        final id = request.url.pathSegments.last;
        if (id == _discoveryId(0)) return _json(_discoveryVideo(0), request);
        if (id == _discoveryId(1)) {
          return _json({
            ...session,
            'description': 'Tracklist:\n0:00 Paper Lantern\n4:00 Glass River',
          }, request);
        }
        expect(id, _discoveryId(2));
        return _json(single, request);
      };

      final snapshots = <List<MusicTrack>>[];
      final tracks = interest
          ? await catalog.getInterestSongs('jazz',
              gridSlotsNeeded: (rows) => 1 - rows.length,
              onPartialResults: snapshots.add)
          : await catalog.getDiscoverySongs(onPartialResults: snapshots.add);

      expect(tracks.map((song) => song.videoId), [_discoveryId(2)]);
      expect(snapshots, isNotEmpty);
      expect(
          snapshots.expand((rows) => rows).map((song) => song.videoId).toSet(),
          {_discoveryId(2)});
      expect(requests.map((request) => request.url.path), [
        '/api/v1/search',
        '/api/v1/videos/${_discoveryId(1)}',
        '/api/v1/videos/${_discoveryId(2)}',
      ]);
    });
  }

  for (final isGenre in [false, true]) {
    test('${isGenre ? 'genre' : 'discovery'} search skips malformed mixed rows',
        () async {
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json([
            'invalid row',
            {'type': 'playlist', 'title': false},
            {..._genreVideo(0), 'lengthSeconds': 'unknown'},
            _genreVideo(1),
            _genreVideo(1),
          ], request);
        }
        expect(request.url.pathSegments.last, _discoveryId(1));
        return _json(_genreVideo(1), request);
      };

      final tracks = isGenre
          ? await catalog.getGenreSongs('jazz')
          : await catalog.getDiscoverySongs();
      expect(tracks.single.videoId, _discoveryId(1));
      expect(requests.map((request) => request.url.path), [
        '/api/v1/search',
        '/api/v1/videos/${_discoveryId(1)}',
      ]);
    });
  }

  test('selected genre fills 50 recording slots across overlapping pages',
      () async {
    final pages = <int>[];
    final inspected = <String>[];
    final snapshots = <List<MusicTrack>>[];
    respond = (request) async {
      expect(request.url.origin, 'https://invidious.example');
      if (request.url.path == '/api/v1/search') {
        expect(request.url.queryParameters['q'], 'jazz music');
        final page = int.parse(request.url.queryParameters['page']!);
        pages.add(page);
        final start = (page - 1) * 19;
        return _json([
          for (var i = start; i < start + 20; i++) _genreVideo(i),
        ], request);
      }
      final id = request.url.pathSegments.last;
      inspected.add(id);
      final index = int.parse(id.replaceAll('v', ''));
      if (index == 3) {
        return http.Response('{"error":"Could not retrieve video"}', 500,
            headers: {'content-type': 'application/json'}, request: request);
      }
      return _json(
          _genreVideo(index, genre: index < 2 ? 'Sports' : 'Music'), request);
    };

    Set<String> recordingSlots(Iterable<MusicTrack> songs) => {
          for (final song in songs)
            song.videoId == _discoveryId(5) ? _discoveryId(2) : song.videoId,
        };
    final tracks = await catalog.getGenreCollection('jazz',
        isCurrent: () => true,
        filterBatch: (batch) async {
          expect(batch.length, lessThanOrEqualTo(8));
          return batch
              .where((song) => song.videoId != _discoveryId(4))
              .toList();
        },
        countSlots: (songs) => recordingSlots(songs).length,
        onPartialResults: snapshots.add);

    expect(tracks.map((track) => track.videoId), [
      for (var i = 2; i < 55; i++)
        if (i != 3 && i != 4) _discoveryId(i)
    ]);
    expect(recordingSlots(tracks), hasLength(50));
    expect(pages, [1, 2, 3]);
    expect(inspected.toSet().length, inspected.length);
    expect(inspected.length, 55);
    expect(snapshots.length, greaterThan(1));
    expect(snapshots.first, hasLength(1));
    expect(snapshots, hasLength(51));
    expect(snapshots.last, tracks);
    expect(() => snapshots.first.clear(), throwsUnsupportedError);
  });

  for (final interrupted in [false, true]) {
    test(
        'selected genre resumes unfinished rows after '
        '${interrupted ? 'suspension' : 'a failed admission'}', () async {
      final continuation = MusicGenreContinuation();
      final pages = <int>[];
      final admissions = <int>[];
      final firstAdmitting = Completer<void>();
      final peer = Completer<void>();
      var current = true;
      var opening = true;
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          final page = int.parse(request.url.queryParameters['page']!);
          pages.add(page);
          return _json(
              switch (page) {
                1 => [_genreVideo(0)],
                2 => [_genreVideo(0), _genreVideo(1), _genreVideo(2)],
                3 => [_genreVideo(2), _genreVideo(3)],
                _ => [],
              },
              request);
        }
        final index =
            int.parse(request.url.pathSegments.last.replaceAll('v', ''));
        return _json(_genreVideo(index), request);
      };
      Future<List<MusicTrack>> load() => catalog.getGenreCollection('jazz',
          continuation: continuation,
          isCurrent: () => current,
          filterBatch: (songs) async {
            final index = int.parse(songs.single.videoId.replaceAll('v', ''));
            admissions.add(index);
            if (opening && index == 2) {
              await firstAdmitting.future.timeout(const Duration(seconds: 5));
            }
            if (opening && index == 1) {
              firstAdmitting.complete();
              await peer.future.timeout(const Duration(seconds: 5));
              if (!interrupted) {
                throw const MusicCatalogException('Failed admission');
              }
            }
            return songs;
          },
          onPartialResults: (songs) {
            if (opening && songs.last.videoId == _discoveryId(2)) {
              expect(songs.map((song) => song.videoId),
                  [_discoveryId(0), _discoveryId(2)]);
              if (interrupted) current = false;
              peer.complete();
            }
          });
      await expectLater(load(), throwsA(isA<MusicCatalogException>()));
      expect(peer.isCompleted, isTrue);
      opening = false;
      current = true;
      final tracks = await load();
      expect(
          tracks.map((song) => song.videoId), List.generate(4, _discoveryId));
      expect(pages, [1, 2, 3, 4, 1, 2, 1, 2]);
      expect(admissions, unorderedEquals([0, 1, 1, 2, 3]));
      for (final index in [0, 1, 2, 3]) {
        expect(
            requests.where((request) =>
                request.url.pathSegments.last == _discoveryId(index)),
            hasLength(1));
      }
    });
  }

  for (final suspended in [false, true]) {
    test(
        'selected genre renews expired playback evidence after '
        '${suspended ? 'suspension' : 'a cooldown'} without refetching songs',
        () async {
      var now = DateTime.utc(2026);
      var current = true;
      final probes = <String>[];
      usePlayableMusicFixtures(db,
          clock: () => now,
          verify: (video) async {
            final noLongerPlayable = video.videoId == _discoveryId(1) &&
                probes.contains(video.videoId);
            probes.add(video.videoId);
            return !noLongerPlayable;
          });
      final policy =
          MusicRecommendationPlayability.forProfile(db, db.profileId);
      bool playable(MusicTrack song) => policy.isKnownPlayable(song.toVideo());
      final continuation = MusicGenreContinuation(isAdmissionCurrent: playable);
      final pages = <int>[];
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          final page = int.parse(request.url.queryParameters['page']!);
          pages.add(page);
          if (page == 2 && suspended) {
            return _json([_genreVideo(1)], request);
          }
          if (!suspended && pages.length == 2) {
            return http.Response('Busy', 429, request: request);
          }
          return _json(page == 1 ? [_genreVideo(0)] : [], request);
        }
        final index =
            int.parse(request.url.pathSegments.last.replaceAll('v', ''));
        return _json(_genreVideo(index), request);
      };
      Future<List<MusicTrack>> load() => catalog.getGenreCollection('jazz',
          isCurrent: () => current,
          continuation: continuation,
          filterBatch: (songs) =>
              policy.filter(songs, toVideo: (song) => song.toVideo()),
          countSlots: (songs) => songs.where(playable).length,
          onPartialResults: (songs) {
            if (suspended && songs.length == 2) current = false;
          });
      await expectLater(
          load(),
          throwsA(suspended
              ? isA<MusicCatalogException>()
              : isA<InvidiousServiceError>()));
      final ids = [_discoveryId(0), if (suspended) _discoveryId(1)];
      expect(probes, ids);
      current = true;
      now = now.add(const Duration(minutes: 9));
      final tracks = await load();
      expect(tracks.single.videoId, _discoveryId(0));
      expect(playable(tracks.single), isTrue);
      expect(probes, [...ids, ...ids]);
      expect(pages, [1, 2, suspended ? 3 : 2, 1, 2, 1, 2]);
      expect(requests, hasLength(7 + ids.length));
    });
  }

  test('selected genre retries the failed page and counts earlier slots',
      () async {
    final pages = <int>[];
    final continuation = MusicGenreContinuation();
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        final page = int.parse(request.url.queryParameters['page']!);
        pages.add(page);
        if (pages.length == 2) {
          return http.Response('Busy', 429, request: request);
        }
        return _json([
          for (var i = 0; i < (page == 1 ? 4 : 55); i++) _genreVideo(i),
        ], request);
      }
      final index =
          int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      return _json(_genreVideo(index), request);
    };
    Future<List<MusicTrack>> load() => catalog.getGenreCollection('jazz',
        isCurrent: () => true, continuation: continuation);
    await expectLater(load(), throwsA(isA<InvidiousServiceError>()));
    final tracks = await load();
    expect(tracks.map((song) => song.videoId), List.generate(50, _discoveryId));
    expect(pages, [1, 2, 2]);
    expect(requests, hasLength(53));
  });

  for (final change in ['instance', 'filter', 'region', 'session', 'genre']) {
    test('a changed $change retires the selected genre continuation', () async {
      final api = Service(httpClient: client);
      catalog = InvidiousMusicCatalogService(api: api);
      var resets = 0;
      var current = true;
      var opening = true;
      final continuation = MusicGenreContinuation(onReset: () => resets++);
      respond = (request) async {
        final row = _genreVideo(opening ? 0 : 1);
        if (request.url.path == '/api/v1/search') {
          return _json(
              request.url.queryParameters['page'] == '1' ? [row] : [], request);
        }
        return _json(row, request);
      };
      Future<List<MusicTrack>> load(String genre) =>
          catalog.getGenreCollection(genre,
              isCurrent: () => current,
              continuation: continuation,
              onPartialResults: (_) {
                if (opening) current = false;
              });
      await expectLater(load('jazz'), throwsA(isA<MusicCatalogException>()));
      switch (change) {
        case 'instance':
          await setMusicSource();
        case 'filter':
          await db.saveFilter(VideoFilter(value: 'Unrelated title'));
        case 'region':
          await db.saveSetting(SettingsValue(browsingCountry, 'JP'));
        case 'session':
          api.clearSessionCaches();
      }
      current = true;
      opening = false;
      final tracks = await load(change == 'genre' ? 'pop' : 'jazz');
      expect(resets, 1);
      expect(tracks.single.videoId, _discoveryId(1));
    });
  }

  test('selected genre counts alternate IDs for one Art Track once', () async {
    final rows = [
      _genreVideo(0),
      {..._genreVideo(0), 'videoId': _discoveryId(1)},
      _genreVideo(2),
    ];
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json(
            request.url.queryParameters['page'] == '1' ? rows : [], request);
      }
      return _json(
          rows.firstWhere(
              (row) => row['videoId'] == request.url.pathSegments.last),
          request);
    };

    final tracks =
        await catalog.getGenreCollection('jazz', isCurrent: () => true);
    expect(tracks, hasLength(2));
    expect(tracks.map((song) => song.title).toSet(),
        {'Discovered song 0', 'Discovered song 2'});
  });

  test('selected genre counts matching verified official audio uploads once',
      () async {
    final rows = [
      for (var i = 0; i < 3; i++)
        {
          ..._discoveryVideo(i),
          'title': 'Test song (Official Audio)',
          'authorVerified': true,
        },
    ];
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json(
            request.url.queryParameters['page'] == '1' ? rows : [], request);
      }
      final id = request.url.pathSegments.last;
      return _json({
        ...rows.firstWhere((row) => row['videoId'] == id),
        'authorVerified': false,
        if (id == _discoveryId(2)) 'authorId': 'UCbbbbbbbbbbbbbbbbbbbbbb',
      }, request);
    };

    final tracks =
        await catalog.getGenreCollection('jazz', isCurrent: () => true);
    expect(tracks.single.videoId, isNot(_discoveryId(2)));
    expect(tracks.single.verifiedRecordingPublisher, isTrue);
  });

  for (final genre in ['techno', 'trance', 'dubstep', 'ska', 'drum and bass']) {
    test('$genre preview and full genre try singles before mix-heavy pages',
        () async {
      final queries = <String>[];
      respond = (request) async {
        expect(request.url.path, '/api/v1/search');
        queries.add(request.url.queryParameters['q']!);
        return _json([], request);
      };
      await catalog.getGenreSongs(genre);
      expect(queries, ['$genre official music video']);
      queries.clear();
      await catalog.getGenreCollection(genre, isCurrent: () => true);
      expect(queries,
          ['$genre official music video', '$genre songs', '$genre music']);
    });
  }

  for (final (genre, title) in [
    ('world', 'Daft Punk - Around The World (Official Music Video)'),
    (
      'trance',
      'Metro Boomin, Travis Scott, Young Thug - Trance (Official Music Video)'
    ),
    ('house', 'Test artist - House (Official Audio)'),
  ]) {
    test('$genre search needs independent evidence for title collisions',
        () async {
      final rows = [
        for (var i = 0; i < 4; i++)
          {
            ..._discoveryVideo(i),
            'title':
                i < 2 ? title : 'Test artist - Recording $i (Official Audio)',
            'authorVerified': true,
            if (i == 0) 'keywords': [genre],
            if (i == 3) 'keywords': ['$genre music'],
          },
      ];
      respond = (request) async {
        if (request.url.path.endsWith('/search')) {
          return _json(
              request.url.queryParameters['page'] == '1' ? rows : [], request);
        }
        final id = request.url.pathSegments.last;
        return _json({
          ...rows.singleWhere((row) => row['videoId'] == id),
          if (id == _discoveryId(1)) 'description': 'Genre: $genre',
          if (id == _discoveryId(2)) 'description': 'Genre: Jazz',
        }, request);
      };
      final songs = await catalog.getGenreSongs(genre);
      expect(
          songs.map((song) => song.videoId),
          unorderedEquals([
            _discoveryId(1),
            _discoveryId(3),
          ]));
      expect(songs.first.videoId, _discoveryId(3));
      final collection =
          await catalog.getGenreCollection(genre, isCurrent: () => true);
      expect(
          collection.map((song) => song.videoId),
          unorderedEquals([
            _discoveryId(1),
            _discoveryId(3),
          ]));
    });
  }

  test('World search keeps listing tags specific to the same publisher',
      () async {
    final rows = [
      for (var i = 0; i < 4; i++)
        {
          ..._discoveryVideo(i),
          'title': i == 3
              ? 'New Song (Official Audio)'
              : 'Ordinary World (Official Audio)',
          'authorVerified': true,
          if (i != 3) 'keywords': ['World Music'],
        },
    ];
    respond = (request) async {
      if (request.url.path.endsWith('/search')) return _json(rows, request);
      final id = request.url.pathSegments.last;
      return _json({
        ...rows.singleWhere((row) => row['videoId'] == id),
        'keywords': [],
        if (id == _discoveryId(1)) 'authorId': 'UCbbbbbbbbbbbbbbbbbbbbbb',
        if (id == _discoveryId(2)) 'description': 'Genre: Jazz',
      }, request);
    };
    final songs = await catalog.getGenreSongs('world');
    expect(songs.map((song) => song.videoId),
        unorderedEquals([_discoveryId(0), _discoveryId(3)]));
  });

  test(
      'World search keeps the genre phrase instead of searching for World alone',
      () async {
    final queries = <String>[];
    respond = (request) async {
      queries.add(request.url.queryParameters['q']!);
      return _json([], request);
    };
    await catalog.getGenreCollection('world', isCurrent: () => true);
    expect(queries,
        ['world music', '"world music" songs', '"world music" official audio']);
  });

  test('selected genre yields a sparse page and resumes its tail after refusal',
      () async {
    final continuation = MusicGenreContinuation();
    final inspected = <int>[];
    final searches = <(String, int)>[];
    var refused = false;
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        final query = request.url.queryParameters['q']!;
        searches.add((query, inspected.length));
        if (query == 'jazz songs' && !refused) {
          refused = true;
          return http.Response('Busy', 429, request: request);
        }
        final ids = switch ((query, request.url.queryParameters['page'])) {
          ('jazz music', '1') => List.generate(120, (i) => i),
          ('jazz songs', '1') => [0, 120],
          _ => <int>[],
        };
        return _json([for (final id in ids) _genreVideo(id)], request);
      }
      final id = int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      inspected.add(id);
      return _json(
          _genreVideo(id, genre: id > 0 && id < 20 ? 'Sports' : 'Music'),
          request);
    };
    Future<List<MusicTrack>> load() => catalog.getGenreCollection('jazz',
        continuation: continuation, isCurrent: () => true);
    await expectLater(
        load(),
        throwsA(isA<InvidiousServiceError>()
            .having((e) => e.statusCode, 'status', 429)));
    expect(searches, [('jazz music', 0), ('jazz songs', 20)]);
    final songs = await load();
    expect(searches[2], ('jazz songs', 20));
    expect(searches.where((entry) => entry.$1 == 'jazz music'), hasLength(1));
    expect(songs.map((song) => song.videoId), [
      _discoveryId(0),
      _discoveryId(120),
      for (var i = 20; i < 68; i++) _discoveryId(i),
    ]);
    expect(inspected.toSet().length, inspected.length);
  });

  test('selected genre stops on repeated detail errors across a sparse turn',
      () async {
    final queries = <String>[];
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        queries.add(request.url.queryParameters['q']!);
        return _json([for (var i = 0; i < 60; i++) _genreVideo(i)], request);
      }
      final id = int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      // The last two IDs of the first turn and their successors mismatch.
      return _json(_genreVideo(id < 18 ? id : 99, genre: 'Sports'), request);
    };
    await expectLater(catalog.getGenreCollection('jazz', isCurrent: () => true),
        throwsA(isA<MusicCatalogException>()));
    expect(queries, ['jazz music']);
  });

  test('selected genre rotates a low-yield phrase and resumes its next page',
      () async {
    final searches = <(String, int)>[];
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        final query = request.url.queryParameters['q']!;
        final page = int.parse(request.url.queryParameters['page']!);
        searches.add((query, page));
        final ids = switch ((query, page)) {
          ('jazz music', 1) => List.generate(20, (i) => i),
          ('jazz music', 2) => List.generate(49, (i) => i + 20),
          _ => <int>[],
        };
        return _json([for (final i in ids) _genreVideo(i)], request);
      }
      final id = int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      return _json(_genreVideo(id), request);
    };

    final tracks = await catalog.getGenreCollection('jazz',
        isCurrent: () => true,
        filterBatch: (songs) async => songs
            .where((song) =>
                int.parse(song.videoId.replaceAll('v', '')) >= 20 ||
                song.videoId == _discoveryId(0))
            .toList());
    expect(searches, [
      ('jazz music', 1),
      ('jazz songs', 1),
      ('jazz official music video', 1),
      ('jazz music', 2),
    ]);
    expect(tracks.map((song) => song.videoId), [
      _discoveryId(0),
      for (var i = 20; i < 69; i++) _discoveryId(i),
    ]);
  });

  test('selected genre fills 50 on short pages despite a repeated page',
      () async {
    final pages = <int>[];
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        expect(request.url.queryParameters['q'], 'jazz music');
        final page = int.parse(request.url.queryParameters['page']!);
        pages.add(page);
        final index = page > 6 ? page - 2 : page - 1;
        return _json([_genreVideo(index)], request);
      }
      final index =
          int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      return _json(_genreVideo(index), request);
    };
    final tracks =
        await catalog.getGenreCollection('jazz', isCurrent: () => true);
    expect(tracks.map((song) => song.videoId), List.generate(50, _discoveryId));
    expect(pages, List.generate(51, (index) => index + 1));
    expect(requests, hasLength(101));
  });

  test(
      'selected genre fills only playable slots across related searches '
      'and retries a refused page on the same instance', () async {
    await setMusicSource();
    final continuation = MusicGenreContinuation();
    final searches = <(String, int)>[];
    final inspected = <int>[];
    var refused = false;
    respond = (request) async {
      expect(request.url.origin, musicPrimary.url);
      if (request.url.path == '/api/v1/search') {
        final query = request.url.queryParameters['q']!;
        final page = int.parse(request.url.queryParameters['page']!);
        searches.add((query, page));
        if (query == 'hip hop songs' && !refused) {
          refused = true;
          return http.Response('Busy', 429, request: request);
        }
        final ids = switch ((query, page)) {
          ('hip hop music', 1) => [0, 1, 2],
          ('hip hop songs', 1) => [0, 1, 2],
          ('hip hop songs', 2) => [2, 3, 4],
          ('hip hop official music video', 1) => List.generate(56, (i) => i),
          _ => <int>[],
        };
        return _json([for (final i in ids) _genreVideo(i)], request);
      }
      final index =
          int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      inspected.add(index);
      return _json(
          _genreVideo(index, genre: index == 3 ? 'Sports' : 'Music'), request);
    };
    Future<List<MusicTrack>> load() => catalog.getGenreCollection('hip-hop/rap',
        continuation: continuation,
        isCurrent: () => true,
        filterBatch: (songs) async =>
            songs.where((song) => song.videoId != _discoveryId(4)).toList(),
        countSlots: (songs) =>
            songs.where((song) => song.videoId != _discoveryId(1)).length);
    await expectLater(
        load(),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.statusCode, 'status', 429)));
    expect(searches, [
      ('hip hop music', 1),
      ('hip hop music', 2),
      ('hip hop songs', 1),
    ]);
    final tracks = await load();
    expect(searches.skip(3), [
      ('hip hop songs', 1),
      ('hip hop songs', 2),
      ('hip hop official music video', 1),
    ]);
    expect(tracks.map((song) => song.videoId), [
      for (var i = 0; i < 53; i++)
        if (i != 3 && i != 4) _discoveryId(i)
    ]);
    expect(inspected, unorderedEquals(List.generate(53, (i) => i)));
  });

  test('selected genre keeps a short result when the backend repeats its page',
      () async {
    respond = (request) async => request.url.path == '/api/v1/search'
        ? _json([_genreVideo(0), _genreVideo(0)], request)
        : _json(_genreVideo(0), request);

    final tracks =
        await catalog.getGenreCollection('jazz', isCurrent: () => true);
    expect(tracks.single.videoId, _discoveryId(0));
    expect(requests.map((r) => r.url.queryParameters['q'] ?? r.url.path), [
      'jazz music',
      '/api/v1/videos/${_discoveryId(0)}',
      'jazz music',
      'jazz music',
      'jazz songs',
      'jazz songs',
      'jazz official music video',
      'jazz official music video',
    ]);
  });

  for (final page in [true, false]) {
    for (final action in ['resume', 'leave', 'cancel']) {
      test(
          'selected genre yields its ${page ? 'page' : 'detail'} to playback ($action)',
          () async {
        final continuation = MusicGenreContinuation();
        final firstId = _discoveryId(0);
        final nextId = _discoveryId(1);
        final heldRead = page ? 'jazz music/2' : nextId;
        final reads = <String>[];
        final started = Completer<void>();
        final release = Completer<void>();
        respond = (request) async {
          final query = request.url.queryParameters;
          final key = request.url.path == '/api/v1/search'
              ? '${query['q']}/${query['page']}'
              : request.url.pathSegments.last;
          reads.add(key);
          if (key == heldRead && !started.isCompleted) {
            final detach = HttpRequestCancellation.current?.onCancel(
                () => release.completeError(const HttpRequestCancelled()));
            started.complete();
            try {
              await release.future;
            } finally {
              detach?.call();
            }
          }
          return _json(
              switch (key) {
                'jazz music/1' => [_genreVideo(0)],
                'jazz music/2' => [_genreVideo(1)],
                _ when key == firstId => _genreVideo(0),
                _ when key == nextId => _genreVideo(1),
                _ => [],
              },
              request);
        };
        Future<List<MusicTrack>> load(bool Function() current) =>
            catalog.getGenreCollection('jazz',
                continuation: continuation, isCurrent: current);
        var visible = true;
        final operation = HttpRequestCancellation();
        final pending = operation.run(() => load(() => visible));
        await started.future;
        final owner = Object();
        final startup = Object();
        MusicStartupPriority.begin(owner, startup);
        final yielded = release.isCompleted;
        final interruptedReads = [
          'jazz music/1',
          firstId,
          'jazz music/2',
          if (!page) nextId
        ];
        try {
          await Future<void>.delayed(Duration.zero);
          expect(reads, interruptedReads);
          if (action == 'leave') visible = false;
          if (action == 'cancel') operation.cancel();
        } finally {
          if (!release.isCompleted) release.complete();
          MusicStartupPriority.end(owner, startup);
        }
        final List<MusicTrack> tracks;
        if (action != 'resume') {
          await expectLater(
              pending,
              throwsA(action == 'cancel'
                  ? isA<HttpRequestCancelled>()
                  : isA<MusicCatalogException>()));
          expect(reads, interruptedReads);
          tracks = await load(() => true);
        } else {
          tracks = await pending;
        }
        expect(yielded, isTrue);
        expect(tracks.map((song) => song.videoId), [firstId, nextId]);
        final pageReads = {'jazz music/1', firstId, 'jazz music/2', nextId};
        expect(reads.where(pageReads.contains),
            [...interruptedReads, heldRead, if (page) nextId]);
      });
    }
  }

  test('selected genre stops searching after the view is closed', () async {
    var current = true;
    respond = (request) async => request.url.path == '/api/v1/search'
        ? _json([_genreVideo(0)], request)
        : _json(_genreVideo(0), request);

    await expectLater(
        catalog.getGenreCollection('jazz',
            isCurrent: () => current,
            onPartialResults: (songs) => current = false),
        throwsA(isA<MusicCatalogException>()));
    expect(requests.map((r) => r.url.path),
        ['/api/v1/search', '/api/v1/videos/${_discoveryId(0)}']);
  });

  for (final selectedGenre in [true, false]) {
    test(
        'publishes ready ${selectedGenre ? 'genre' : 'discovery'} songs ahead of a slow first recording',
        () async {
      final release = Completer<void>();
      final secondReady = Completer<void>();
      final snapshots = <List<String>>[];
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          final page = request.url.queryParameters['page'];
          return _json(
              page == '1' ? [_genreVideo(0), _genreVideo(1)] : [], request);
        }
        final index =
            int.parse(request.url.pathSegments.last.replaceAll('v', ''));
        if (index == 0) await release.future;
        return _json(_genreVideo(index), request);
      };
      void report(List<MusicTrack> songs) {
        snapshots.add(songs.map((song) => song.videoId).toList());
        if (!secondReady.isCompleted) secondReady.complete();
      }

      final pending = selectedGenre
          ? catalog.getGenreCollection('jazz',
              isCurrent: () => true, onPartialResults: report)
          : catalog.getDiscoverySongs(onPartialResults: report);
      try {
        await secondReady.future.timeout(const Duration(seconds: 3));
        expect(snapshots.single, [_discoveryId(1)]);
      } finally {
        release.complete();
      }
      final tracks = await pending;
      expect(tracks.map((track) => track.videoId),
          [_discoveryId(0), _discoveryId(1)]);
      expect(snapshots.last, tracks.map((track) => track.videoId));
    });
  }

  for (final (label, error) in [
    ('native rate limit', const NerdVpnAccessRequired('rateLimited')),
    ('gateway authentication', const GatewayAuthenticationRequired()),
    ('gateway transport', const GatewayTransportUnavailable()),
    for (final status in [401, 403])
      ('HTML $status', http.Response('<html>Sign in</html>', status)),
    ('invalid scope', http.Response('{"error":"Invalid scope"}', 400)),
  ]) {
    test('selected genre stops on $label and retries the same recording',
        () async {
      await NetworkProxy.instance
          .initialize(saved: '{"enabled":true}', configureNative: false);
      final continuation = MusicGenreContinuation();
      final inspected = <int>[];
      var blocked = true;
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          final firstPage = request.url.queryParameters['q'] == 'jazz music' &&
              request.url.queryParameters['page'] == '1';
          return _json(firstPage ? List.generate(5, (i) => _genreVideo(i)) : [],
              request);
        }
        final id = int.parse(request.url.pathSegments.last.replaceAll('v', ''));
        inspected.add(id);
        if (blocked && id > 0) {
          if (error is http.Response) return error;
          throw error;
        }
        if (id == 2) return http.Response('Item error', 500, request: request);
        return _json(_genreVideo(id), request);
      };
      Future<List<MusicTrack>> load() => catalog.getGenreCollection('jazz',
          isCurrent: () => true, continuation: continuation);

      final rejection = error is http.Response
          ? isA<InvidiousServiceError>()
              .having((e) => e.statusCode, 'HTTP status', error.statusCode)
              .having(
                  (e) => e.blocksFurtherFeedRequests, 'blocks requests', true)
          : same(error);
      await expectLater(load(), throwsA(rejection));
      expect(inspected, [0, 1]);
      expect(
          requests.where((r) => r.url.path == '/api/v1/search'), hasLength(1));

      blocked = false;
      final tracks = await load();
      expect(inspected, [0, 1, 1, 2, 3, 4]);
      expect(
          tracks.map((song) => song.videoId), [0, 1, 3, 4].map(_discoveryId));
    });
  }

  test('selected genre retains earlier progress on a later instance cooldown',
      () async {
    final snapshots = <List<MusicTrack>>[];
    final checked = <String>[];
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json([for (var i = 0; i < 10; i++) _genreVideo(i)], request);
      }
      final index =
          int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      if (index == 5) {
        return http.Response('Back off', 429,
            request: request, headers: {'retry-after': '60'});
      }
      return _json(_genreVideo(index), request);
    };
    await expectLater(
        catalog.getGenreCollection('pop',
            isCurrent: () => true,
            filterBatch: (songs) async {
              checked.addAll(songs.map((song) => song.videoId));
              return songs;
            },
            onPartialResults: snapshots.add),
        throwsA(isA<InvidiousServiceError>()
            .having((e) => e.statusCode, 'status', 429)));
    final published = snapshots.last.map((song) => song.videoId);
    expect(
        published, containsAll([for (var i = 0; i < 4; i++) _discoveryId(i)]));
    expect(checked, containsAll(published));
    expect(checked, isNot(contains(_discoveryId(5))));
    expect(requests.where((r) => r.url.path == '/api/v1/search'), hasLength(1));
    expect(requests.length, lessThanOrEqualTo(8));
  });

  test('genre search stops after four inspections when enough songs verify',
      () async {
    respond = (request) async {
      expect(request.url.origin, 'https://invidious.example');
      if (request.url.path == '/api/v1/search') {
        expect(request.url.queryParameters['q'], 'jazz music');
        expect(request.url.queryParameters['type'], 'video');
        return _json(
            [for (var index = 0; index < 6; index++) _genreVideo(index)],
            request);
      }
      final index = int.parse(request.url.pathSegments.last.substring(10));
      return _json(
          _genreVideo(index, genre: index == 1 ? 'Sports' : 'Music'), request);
    };

    final songs = await catalog.getGenreSongs('jazz');
    expect(songs.map((song) => song.videoId), [
      for (final index in [0, 2, 3]) _discoveryId(index)
    ]);
    expect(requests.map((request) => request.url.path), [
      '/api/v1/search',
      for (var index = 0; index < 4; index++)
        '/api/v1/videos/${_discoveryId(index)}',
    ]);
  });

  test('trusted genre lists distinguish classical collections from long works',
      () {
    final work = Video.fromJson({
      ..._genreVideo(0),
      'title': 'Symphony No. 9 in D minor, Op. 125',
      'lengthSeconds': 7500,
    });
    expect(isGenreRecording(work, trustedGenreList: true), isTrue);
    for (final collection in [
      work.copyWith(title: '50 Most Beautiful Classical Pieces'),
      work.copyWith(author: 'Various Artists - Topic'),
      work.copyWith(title: 'Classical Essentials Playlist'),
    ]) {
      expect(isGenreRecording(collection, trustedGenreList: true), isFalse);
    }
  });

  test(
      'genre filters distinguish noise loops and continuous channels from named songs',
      () {
    final row = Video.fromJson(_genreVideo(0));
    for (final (title, seconds, collection) in [
      ('White Noise 90 Minutes', 5416, true),
      ('Pink Noise For Sleeping (Loopable)', 300, true),
      ('White Noise 11:11 (Continuous Loop)', 672, true),
      ('Relaxing Christmas Piano Music 24/7 - Sleep, Study & Relax', 433, true),
      ('White Noise', 203, false),
      ('24/7 (Official Music Video)', 235, false),
      ('Sleep', 240, false),
      ('A Smaller Moon (Sleep)', 209, false),
      ('24/7 (Club Mix)', 427, false),
    ]) {
      expect(
          isGenreRecordingCollection(
              row.copyWith(title: title, lengthSeconds: seconds)),
          collection,
          reason: title);
    }
  });

  test('genre collection labels distinguish sets, editions and song sections',
      () {
    final work = Video.fromJson({..._genreVideo(0), 'lengthSeconds': 4500});
    for (final title in [
      'Evening Selection (Nonstop House Mix)',
      'Evening Selection (Continuous Deep House Mix)',
      'Evening Selection (Multi-Track Mix)',
      'Evening Selection (2-Hour House Mix)',
      'Festival Recording: Full DJ-set',
      'Drum & Bass Yearmix 2026',
      'Best Drum & Bass Set 2023 | Artist One, Artist Two',
      'Uplifting Trance Set',
      '1 Hour of World Music - Music From Different Cultures',
      'Evening Selection [Full‑Album]',
    ]) {
      expect(isGenreRecordingCollection(work.copyWith(title: title)), isTrue,
          reason: title);
    }
    for (final title in [
      'Best of Me (Live)',
      'Long Passage (Extended Mix)',
      'Long Passage (Elena Ferris Mix)',
      'Summer Sunset',
      'Set Me Free (Extended Mix)',
    ]) {
      expect(
          isGenreRecording(work.copyWith(title: title), trustedGenreList: true),
          isTrue,
          reason: title);
    }
    for (final (description, collection) in [
      ('Tracklist:\n[0:00] Opening\n[5:00] Crossing\n[10:00] Night', true),
      ('0:00 Iris - Opening\n5:00 Birch - Crossing\n10:00 Fern - Night', true),
      ('Timestamps:\n0:00 Intro\n5:00 Verse\n10:00 Outro', false),
      ('0:00 I - Lento\n5:00 II - Andante\n10:00 III - Allegro', false),
    ]) {
      expect(
          isGenreRecordingCollection(work.copyWith(description: description)),
          collection,
          reason: description);
    }
  });

  test('genre previews inspect recordings and skip continuous sets', () async {
    const instance = Server(url: 'https://yt.chocolatemoo53.com');
    await db.upsertServer(instance);
    await db.useServer(instance);
    final rows = [
      {
        ..._discoveryVideo(0),
        'title': 'House Mix 2026 - 2 Hours DJ Set',
        'authorVerified': true,
        'lengthSeconds': 7200,
      },
      {
        ..._discoveryVideo(1, genre: null),
        'title': 'Test artist - Islands (Official Audio)',
        'author': 'Test artist - Topic',
        'authorVerified': true,
      },
      _discoveryVideo(2),
      {
        ..._genreVideo(3),
        'title': 'Long Passage (Extended Mix)',
        'lengthSeconds': 1500,
      },
      {
        ..._genreVideo(4),
        'title': 'Long Movement',
        'lengthSeconds': 2100,
        'authorVerified': true,
      },
    ];
    final inspected = <String>[];
    respond = (request) async {
      if (request.url.path.endsWith('/search')) return _json(rows, request);
      final id = request.url.pathSegments.last;
      inspected.add(id);
      final row = rows.singleWhere((row) => row['videoId'] == id);
      return _json({
        ...row,
        if (id == _discoveryId(4))
          'description': 'Tracklist:\n00:00 First\n05:10 Second\n15:00 Third',
      }, request);
    };
    final songs = await catalog.getGenreSongs('house');
    expect(songs.map((song) => song.videoId),
        unorderedEquals([_discoveryId(1), _discoveryId(3)]));
    expect(inspected, isNot(contains(_discoveryId(0))));
  });

  for (final isGenre in [false, true]) {
    test('${isGenre ? 'genre' : 'discovery'} looks past a nonmusic first batch',
        () async {
      final initialLimit = isGenre ? 4 : 8;
      final songIndex = initialLimit + 1;
      respond = (request) async {
        expect(request.url.origin, 'https://invidious.example');
        if (request.url.path == '/api/v1/search') {
          return _json([
            for (var index = 0; index < initialLimit + 6; index++)
              _genreVideo(index),
          ], request);
        }
        final index =
            int.parse(request.url.pathSegments.last.replaceAll('v', ''));
        return _json(
            _genreVideo(index,
                genre: index == songIndex ? 'Music' : 'Entertainment'),
            request);
      };

      final songs = isGenre
          ? await catalog.getGenreSongs('jazz')
          : await catalog.getDiscoverySongs();
      expect(songs.map((song) => song.videoId), [_discoveryId(songIndex)]);
      expect(requests.map((request) => request.url.path), [
        '/api/v1/search',
        for (var index = 0; index < initialLimit + 4; index++)
          '/api/v1/videos/${_discoveryId(index)}',
      ]);
    });
  }

  test('discovery supplements a single verified song from the first eight',
      () async {
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json([
          for (var index = 0; index < 18; index++) _discoveryVideo(index),
        ], request);
      }
      final index =
          int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      return _json(
          _discoveryVideo(index,
              genre: index == 7 || index == 8 || index >= 12
                  ? 'Music'
                  : 'Entertainment'),
          request);
    };

    final songs = await catalog.getDiscoverySongs();
    expect(
        songs.map((song) => song.videoId), [_discoveryId(7), _discoveryId(8)]);
    expect(requests.map((request) => request.url.path), [
      '/api/v1/search',
      for (var index = 0; index < 12; index++)
        '/api/v1/videos/${_discoveryId(index)}',
    ]);
  });

  for (final hasMusicWithinBudget in [true, false]) {
    test(
        hasMusicWithinBudget
            ? 'empty discovery verifies songs beyond the first twelve'
            : 'empty discovery inspects at most sixteen recordings', () async {
      respond = (request) async {
        expect(request.url.origin, 'https://invidious.example');
        if (request.url.path == '/api/v1/search') {
          return _json([
            for (var index = 0; index < 18; index++) _discoveryVideo(index),
          ], request);
        }
        final index =
            int.parse(request.url.pathSegments.last.replaceAll('v', ''));
        return _json(
            _discoveryVideo(index,
                genre: index >= (hasMusicWithinBudget ? 14 : 16)
                    ? 'Music'
                    : 'Entertainment'),
            request);
      };

      final songs = await catalog.getDiscoverySongs();
      expect(songs.map((song) => song.videoId), [
        if (hasMusicWithinBudget) ...[_discoveryId(14), _discoveryId(15)],
      ]);
      expect(requests.map((request) => request.url.path), [
        '/api/v1/search',
        for (var index = 0; index < 16; index++)
          '/api/v1/videos/${_discoveryId(index)}',
      ]);
    });
  }

  test('discovery does not spend lookups on recordings already displayed',
      () async {
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json([
          for (var index = 0; index < 14; index++) _discoveryVideo(index),
        ], request);
      }
      final index =
          int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      return _json(
          _discoveryVideo(index,
              genre: index < 2 || index == 10 || index == 11
                  ? 'Music'
                  : 'Entertainment'),
          request);
    };

    final songs = await catalog
        .getDiscoverySongs(excludeVideoIds: {_discoveryId(0), _discoveryId(1)});
    expect(songs.map((song) => song.videoId),
        [_discoveryId(10), _discoveryId(11)]);
    expect(requests.map((request) => request.url.path), [
      '/api/v1/search',
      for (var index = 2; index < 14; index++)
        '/api/v1/videos/${_discoveryId(index)}',
    ]);
  });

  test('an empty discovery does not extend its scan after a server error',
      () async {
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json([
          for (var index = 0; index < 18; index++) _discoveryVideo(index),
        ], request);
      }
      final index =
          int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      if (index == 11) {
        return http.Response('Unavailable', 503, request: request);
      }
      return _json(
          _discoveryVideo(index,
              genre: index >= 12 ? 'Music' : 'Entertainment'),
          request);
    };

    await expectLater(catalog.getDiscoverySongs(),
        throwsA(isA<MusicCatalogConnectionFailure>()));
    expect(requests.map((request) => request.url.path), [
      '/api/v1/search',
      for (var index = 0; index < 12; index++)
        '/api/v1/videos/${_discoveryId(index)}',
    ]);
  });

  test('an unavailable recording does not stop Music discovery', () async {
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json([
          for (var index = 0; index < 12; index++) _discoveryVideo(index),
        ], request);
      }
      final index =
          int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      if (index == 1) {
        return http.Response('{"error":"Video unavailable"}', 404,
            headers: {'content-type': 'application/json'}, request: request);
      }
      if (index == 2) {
        return http.Response('{"error":"This video is unavailable"}', 500,
            headers: {'content-type': 'application/json'}, request: request);
      }
      return _json(
          _discoveryVideo(index, genre: index >= 8 ? 'Music' : 'Entertainment'),
          request);
    };

    final songs = await catalog.getDiscoverySongs();
    expect(songs.map((song) => song.videoId), [
      for (var index = 8; index < 12; index++) _discoveryId(index),
    ]);
    expect(requests.map((request) => request.url.path), [
      '/api/v1/search',
      for (var index = 0; index < 12; index++)
        '/api/v1/videos/${_discoveryId(index)}',
    ]);
  });

  test('an unsuccessful detail request keeps the original genre budget',
      () async {
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json([
          for (var index = 0; index < 8; index++) _genreVideo(index),
        ], request);
      }
      final index =
          int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      if (index == 1) {
        return http.Response('Unavailable', 503, request: request);
      }
      return _json(_genreVideo(index, genre: 'Entertainment'), request);
    };

    await expectLater(catalog.getGenreSongs('jazz'),
        throwsA(isA<MusicCatalogConnectionFailure>()));
    expect(requests.map((request) => request.url.path), [
      '/api/v1/search',
      for (var index = 0; index < 4; index++)
        '/api/v1/videos/${_discoveryId(index)}',
    ]);
  });

  test('a failed supplemental batch preserves tracks and stops further lookups',
      () async {
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json([
          for (var index = 0; index < 8; index++) _genreVideo(index),
        ], request);
      }
      final index =
          int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      if (index == 4) {
        return http.Response('Unavailable', 503, request: request);
      }
      return _json(
          _genreVideo(index, genre: index == 5 ? 'Music' : 'Entertainment'),
          request);
    };

    final songs = await catalog.getGenreSongs('jazz');
    expect(songs.map((song) => song.videoId), [_discoveryId(5)]);
    expect(requests.map((request) => request.url.path), [
      '/api/v1/search',
      for (var index = 0; index < 6; index++)
        '/api/v1/videos/${_discoveryId(index)}',
    ]);
  });

  test('unsupported and cancelled genres make no instance requests', () async {
    expect(await catalog.getGenreSongs('unsupported'), isEmpty);
    await expectLater(catalog.getGenreSongs('pop', isCurrent: () => false),
        throwsA(isA<MusicCatalogException>()));
    expect(requests, isEmpty);
  });

  test('genre verification forwards instance cooldowns before the next batch',
      () async {
    await NetworkProxy.instance.initialize(
        saved: '{"enabled":true,"host":"127.0.0.1","port":19050}',
        configureNative: false);
    respond = (request) async => request.url.path == '/api/v1/search'
        ? _json([_genreVideo(0), _genreVideo(1)], request)
        : http.Response('Rate limited', 429,
            headers: {'retry-after': '120'}, request: request);
    await expectLater(
        catalog.getGenreSongs('pop'),
        throwsA(isA<InvidiousServiceError>().having((error) => error.retryAfter,
            'Retry-After', const Duration(minutes: 2))));
    expect(requests.map((request) => request.url.path),
        ['/api/v1/search', '/api/v1/videos/${_discoveryId(0)}']);
  });

  for (final genre in [false, true]) {
    test(
        '${genre ? 'genre' : 'artist'} batch reports cooldown and retains verified tracks',
        () async {
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(
              [for (var index = 0; index < 4; index++) _genreVideo(index)],
              request);
        }
        if (request.url.pathSegments.last == _discoveryId(0)) {
          return _json(_genreVideo(0), request);
        }
        return http.Response('Slow down', 429,
            request: request, headers: {'retry-after': '60'});
      };
      final rejections = <InvidiousServiceError>[];
      final tracks = genre
          ? await catalog.getGenreSongs('pop',
              onInstanceFailure: rejections.add)
          : await catalog.getDiscoverySongs(
              artist: 'Artist', onInstanceFailure: rejections.add);
      expect(tracks.single.videoId, _discoveryId(0));
      expect(rejections.single.retryAfter, const Duration(minutes: 1));
      expect(requests, hasLength(3));
    });
  }

  test('artist discovery skips saved songs and verifies only new candidates',
      () async {
    await MusicLibraryService.forProfile(db, db.profileId).save(
      MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: _discoveryId(0),
        title: 'Already saved',
        subtitle: 'A & B',
      ),
    );
    respond = (request) async {
      expect(request.url.origin, 'https://invidious.example');
      if (request.url.path == '/api/v1/search') {
        expect(request.url.queryParameters['q'], 'A & B official audio');
        return _json([
          _discoveryVideo(0),
          _discoveryVideo(1),
          _discoveryVideo(2),
          _discoveryVideo(2),
        ], request);
      }
      return _json(
        request.url.pathSegments.last == _discoveryId(1)
            ? _discoveryVideo(1, genre: 'Sports')
            : _discoveryVideo(2),
        request,
      );
    };

    final results = await catalog.getDiscoverySongs(artist: ' A & B ');
    expect(results.single.videoId, _discoveryId(2));
    expect(requests.map((request) => request.url.path), [
      '/api/v1/search',
      '/api/v1/videos/${_discoveryId(1)}',
      '/api/v1/videos/${_discoveryId(2)}',
    ]);
  });

  test(
      'discovery deduplicates and finds six songs in its first eight inspections',
      () async {
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json([
          {..._song(), 'videoId': '../invalid'},
          for (var index = 0; index < 12; index++) ...[
            _discoveryVideo(index),
            _discoveryVideo(index)
          ],
        ], request);
      }
      final id = request.url.pathSegments.last;
      final index = int.parse(id.replaceAll('v', ''));
      return _json(
          _discoveryVideo(index, genre: index < 2 ? 'Sports' : 'Music'),
          request);
    };
    final songs = await catalog.getDiscoverySongs();
    expect(songs.map((song) => song.videoId),
        [for (var index = 2; index < 8; index++) _discoveryId(index)]);
    final loaded =
        requests.skip(1).map((request) => request.url.pathSegments.last);
    expect(loaded.toSet(), hasLength(8));
    expect(requests, hasLength(9));
  });

  test('discovery stops inspecting after six verified songs', () async {
    respond = (request) async => request.url.path == '/api/v1/search'
        ? _json(
            [for (var index = 0; index < 12; index++) _discoveryVideo(index)],
            request)
        : _json(
            _discoveryVideo(
                int.parse(request.url.pathSegments.last.replaceAll('v', ''))),
            request);
    expect(await catalog.getDiscoverySongs(), hasLength(6));
    expect(requests, hasLength(7));
  });

  group('Discover grid scheduling', () {
    Map<String, Object?> preview(int i) => {
          ..._song(id: _discoveryId(i)),
          'title': 'Test artist - Song $i (Official Audio)',
          'authorVerified': true,
        };

    test('a full grid of official audio previews uses just Invidious search',
        () async {
      respond = (request) async {
        expect(request.url.path, '/api/v1/search');
        expect(request.url.queryParameters['q'], 'official audio');
        return _json([
          for (var i = 0; i < 9; i++) preview(i),
          {...preview(9), 'genre': 'Gaming'},
          {...preview(10), 'authorVerified': false},
          {...preview(11), 'liveNow': true},
          {...preview(12), 'isListed': false},
          {...preview(13), 'authorId': 'invalid'},
          {...preview(14), 'lengthSeconds': 0},
          {...preview(15), 'title': 'Other upload'},
          preview(16),
          preview(0),
        ], request);
      };
      final tracks = await catalog.getDiscoverySongs(
          excludeVideoIds: {_discoveryId(16)},
          gridSlotsNeeded: (songs) => 18 - songs.length);
      expect(requests, hasLength(1));
      expect(tracks.map((song) => song.videoId),
          unorderedEquals(List.generate(9, _discoveryId)));
      for (final track in tracks) {
        expect(track.discoveryPreview, isTrue);
        expect(track.verifiedRecordingPublisher, isFalse);
        expect(track.playbackVideo, isNull);
        expect(track.toVideo().adaptiveFormats, isNull);
      }
    });

    for (final interest in [true, false]) {
      test(
          '${interest ? 'Interest' : 'Music video fallback'} grid shows trusted previews with artwork before any detail lookup',
          () async {
        final partial = <List<MusicTrack>>[];
        respond = (request) async {
          if (request.url.path != '/api/v1/search') {
            return _json(_discoveryVideo(10), request);
          }
          final terms = request.url.queryParameters['q'];
          if (!interest && terms == 'official audio') return _json([], request);
          expect(terms, interest ? 'jazz music' : 'official music video');
          return _json([
            for (var i = 0; i < 9; i++)
              {
                ...preview(i),
                'videoThumbnails': [
                  {
                    'quality': 'high',
                    'url': '/vi/${_discoveryId(i)}/hqdefault.jpg',
                    'width': 480,
                    'height': 360
                  }
                ]
              },
            {...preview(9), 'authorVerified': false},
            {...preview(10), 'genre': 'Gaming'},
            {...preview(11), 'liveNow': true},
          ], request);
        };
        int remaining(List<MusicTrack> rows) => 18 - rows.length;
        final rows = interest
            ? await catalog.getInterestSongs('jazz',
                gridSlotsNeeded: remaining, onPartialResults: partial.add)
            : await catalog.getDiscoverySongs(
                gridSlotsNeeded: remaining, onPartialResults: partial.add);
        expect(requests.map((request) => request.url.path),
            [if (!interest) '/api/v1/search', '/api/v1/search']);
        expect(rows.map((row) => row.videoId),
            unorderedEquals(List.generate(9, _discoveryId)));
        expect(partial.single, rows);
        expect(
            rows.every((row) =>
                row.discoveryPreview &&
                row.playbackVideo == null &&
                row.displayThumbnails.isNotEmpty),
            isTrue);
      });
    }

    test('eight previews appear before the one missing detail is requested',
        () async {
      final snapshots = <List<MusicTrack>>[];
      final pages = <int>[];
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json([
            for (var i = 0; i < 8; i++) preview(i),
            for (var i = 8; i < 20; i++) _discoveryVideo(i),
          ], request);
        }
        expect(snapshots.single, hasLength(8));
        expect(request.url.pathSegments.last, _discoveryId(8));
        return _json(_discoveryVideo(8), request);
      };
      final tracks = await catalog.getMoreDiscoverySongs(
          page: 2,
          excludeVideoIds: const {},
          isCurrent: () => true,
          gridSlotsNeeded: (rows) => 18 - rows.length,
          onInstanceFailure: (error) => fail('$error'),
          onNextPage: pages.add,
          onPartialResults: snapshots.add);
      expect(requests, hasLength(2));
      expect(pages, [3]);
      expect(snapshots, hasLength(2));
      expect(() => snapshots.first.clear(), throwsUnsupportedError);
      expect(snapshots.first.every((song) => song.discoveryPreview), isTrue);
      expect(snapshots.last, tracks);
      expect(
          tracks.map((song) => song.videoId), List.generate(9, _discoveryId));
      expect(tracks.last.discoveryPreview, isFalse);
    });

    test('a hidden preview does not count towards a smaller visible target',
        () async {
      respond = (request) async => request.url.path == '/api/v1/search'
          ? _json(
              [preview(0), preview(1), _discoveryVideo(2), _discoveryVideo(3)],
              request)
          : _json(_discoveryVideo(2), request);
      final tracks = await catalog.getDiscoverySongs(
          gridSlotsNeeded: (rows) =>
              2 - rows.where((song) => song.videoId != _discoveryId(0)).length);
      expect(requests, hasLength(2));
      expect(requests.last.url.pathSegments.last, _discoveryId(2));
      expect(
          tracks.map((song) => song.videoId), List.generate(3, _discoveryId));
    });

    test('cancellation from the preview stops all detail work', () async {
      var current = true;
      respond =
          (request) async => _json([preview(0), _discoveryVideo(1)], request);
      await expectLater(
          catalog.getDiscoverySongs(
              isCurrent: () => current,
              gridSlotsNeeded: (rows) => 9 - rows.length,
              onPartialResults: (_) => current = false),
          throwsA(isA<MusicCatalogException>()));
      expect(requests, hasLength(1));
    });

    test('a detail cooldown keeps the preview and prevents another search',
        () async {
      final failures = <InvidiousServiceError>[];
      respond = (request) async => request.url.path == '/api/v1/search'
          ? _json([preview(0), _discoveryVideo(1)], request)
          : http.Response('Rate limited', 429,
              request: request, headers: {'retry-after': '120'});
      final tracks = await catalog.getDiscoverySongs(
          gridSlotsNeeded: (rows) => 9 - rows.length,
          onInstanceFailure: failures.add);
      expect(tracks.single.videoId, _discoveryId(0));
      expect(failures.single.statusCode, 429);
      expect(failures.single.retryAfter, const Duration(minutes: 2));
      expect(requests, hasLength(2));
    });

    for (final previews in [true, false]) {
      test(
          'prefers verified audio and retains a different edition (previews: $previews)',
          () async {
        Map<String, Object?> row(int i) => {
              ..._discoveryVideo(i),
              'title': switch (i) {
                0 => 'Test artist - Sunrise (Official Music Video)',
                1 => 'Test artist - Sunrise (Official Audio)',
                _ => 'Test artist - Sunrise (Live) (Official Audio)',
              },
              'authorVerified': true,
              'lengthSeconds': i == 0 ? 218 : 212,
            };
        final audio = Completer<void>();
        respond = (request) async {
          if (request.url.path == '/api/v1/search') {
            expect(request.url.queryParameters['q'], 'official audio');
            return _json([
              for (var i = 0; i < 3; i++)
                {...row(i), if (!previews) 'lengthSeconds': null},
            ], request);
          }
          final id = request.url.pathSegments.last;
          if (id == _discoveryId(1)) await audio.future;
          return _json(row(int.parse(id.substring(10))), request);
        };
        final tracks = await catalog.getDiscoverySongs(
            gridSlotsNeeded: (songs) => 9 - songs.length,
            onPartialResults: (_) {
              if (!audio.isCompleted) audio.complete();
            });
        expect(
            requests[1].url.pathSegments.last, _discoveryId(previews ? 0 : 1));
        expect(tracks.map((song) => song.videoId),
            [_discoveryId(1), _discoveryId(2)]);
        expect(requests, hasLength(previews ? 2 : 4));
      });
    }

    test('empty audio discovery can still find a same-artist music video',
        () async {
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(
              request.url.queryParameters['q'] == 'Test artist official audio'
                  ? []
                  : [_discoveryVideo(0)],
              request);
        }
        return _json(_discoveryVideo(0), request);
      };
      final tracks = await catalog.getDiscoverySongs(
          artist: 'Test artist', gridSlotsNeeded: (rows) => 9 - rows.length);
      expect(tracks.single.videoId, _discoveryId(0));
      expect(
          requests
              .where((r) => r.url.path == '/api/v1/search')
              .map((r) => r.url.queryParameters['q']),
          [
            'Test artist official audio',
            'Test artist official music video',
          ]);
    });

    test('an audio search cooldown prevents a video fallback', () async {
      respond = (request) async => http.Response('{"error":"Wait"}', 429,
          headers: {'content-type': 'application/json', 'retry-after': '180'},
          request: request);
      await expectLater(
          catalog.getDiscoverySongs(
              gridSlotsNeeded: (songs) => 9 - songs.length),
          throwsA(isA<InvidiousServiceError>()));
      expect(requests.single.url.queryParameters['q'], 'official audio');
    });

    int indexOf(http.Request request) =>
        int.parse(request.url.pathSegments.last.replaceAll('v', ''));

    Map<String, Object?> incomplete(int i) => {
          ..._discoveryVideo(i, genre: ''),
          'lengthSeconds': 0,
          'isListed': true,
          'formatStreams': [],
          'adaptiveFormats': [],
          'dashUrl': '/api/manifest/dash/id/${_discoveryId(i)}',
        };

    for (final grid in [false, true]) {
      test('incomplete recording details stop repeated discovery (grid: $grid)',
          () async {
        respond = (request) async => request.url.path == '/api/v1/search'
            ? _json(List.generate(20, (i) => _discoveryVideo(i)), request)
            : _json(incomplete(indexOf(request)), request);

        for (var attempt = 0; attempt < 2; attempt++) {
          final start = requests.length;
          await expectLater(
              catalog.getDiscoverySongs(
                  gridSlotsNeeded: grid ? (rows) => 9 - rows.length : null,
                  includePlaybackWindow: grid),
              throwsA(isA<MusicDiscoveryIncomplete>()
                  .having(musicDiscoveryMustStop, 'stop discovery', isTrue)
                  .having((error) => error.statusCode, 'HTTP error', isNull)));
          final batch = requests.skip(start);
          expect(
              batch.where((r) => r.url.path == '/api/v1/search'), hasLength(1));
          final details = batch.skip(1).map((r) => r.url.path);
          expect(details.length, grid ? equals(3) : inInclusiveRange(3, 4));
          expect(details.toSet(), hasLength(details.length));
        }
      });
    }

    test('selected genre retries unfinished details after incomplete metadata',
        () async {
      final continuation = MusicGenreContinuation();
      final inspected = <int>[];
      final snapshots = <List<MusicTrack>>[];
      var healthy = false;
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(List.generate(55, (i) => _genreVideo(i)), request);
        }
        final i = indexOf(request);
        inspected.add(i);
        return _json(healthy ? _genreVideo(i) : incomplete(i), request);
      };
      Future<List<MusicTrack>> load() => catalog.getGenreCollection('jazz',
          isCurrent: () => true,
          continuation: continuation,
          filterBatch: (songs) async => songs,
          onPartialResults: snapshots.add);

      await expectLater(load(), throwsA(isA<MusicDiscoveryIncomplete>()));
      expect(inspected, [0, 1, 2]);
      expect(snapshots, isEmpty);

      healthy = true;
      final rows = await load();
      expect(rows.map((row) => row.videoId), List.generate(50, _discoveryId));
      expect(inspected.skip(3), List.generate(50, (i) => i));
      expect(
          requests.where((r) => r.url.path == '/api/v1/search'), hasLength(1));
    });

    test('selected genre retries short pages with incomplete tracks', () async {
      final continuation = MusicGenreContinuation();
      final inspected = <int>[];
      final searches = <String>[];
      var healthy = false;
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          final params = request.url.queryParameters;
          if (params['q'] != 'jazz music') return _json([], request);
          final page = params['page']!;
          searches.add(page);
          final ids = switch (page) {
            '1' || '2' || '3' => [int.parse(page) - 1],
            '4' => [for (var i = 3; i < 50; i++) i],
            _ => <int>[],
          };
          return _json([for (final i in ids) _genreVideo(i)], request);
        }
        final i = indexOf(request);
        inspected.add(i);
        return _json(healthy ? _genreVideo(i) : incomplete(i), request);
      };
      Future<List<MusicTrack>> load() => catalog.getGenreCollection('jazz',
          isCurrent: () => true, continuation: continuation);

      await expectLater(load(), throwsA(isA<MusicDiscoveryIncomplete>()));
      expect(inspected, [0, 1, 2]);
      healthy = true;
      final tracks = await load();
      expect(tracks.map((row) => row.videoId), List.generate(50, _discoveryId));
      expect(inspected.skip(3), List.generate(50, (i) => i));
      expect(searches, ['1', '2', '3', '4']);
    });

    for (final boundary in ['page', 'sparse turn', 'suspended page']) {
      test('selected genre retries incomplete details across a $boundary',
          () async {
        final continuation = MusicGenreContinuation();
        final inspected = <int>[];
        final searches = <(String, String)>[];
        final sparse = boundary == 'sparse turn';
        final suspended = boundary == 'suspended page';
        var healthy = false;
        var current = true;
        respond = (request) async {
          if (request.url.path == '/api/v1/search') {
            final params = request.url.queryParameters;
            final key = (params['q']!, params['page']!);
            searches.add(key);
            if (suspended && !healthy && key == ('jazz music', '2')) {
              current = false;
            }
            final ids = switch (key) {
              ('jazz music', '1') => [
                  for (var i = 0; i < 20; i++) i,
                  if (sparse)
                    for (var i = 21; i < 71; i++) i,
                ],
              ('jazz music', '2') when !sparse => [
                  for (var i = 18; i < 55; i++) i
                ],
              ('jazz songs', '1') when sparse => [20],
              _ => <int>[],
            };
            return _json([for (final i in ids) _genreVideo(i)], request);
          }
          final i = indexOf(request);
          inspected.add(i);
          if (!healthy && i >= 18) return _json(incomplete(i), request);
          final miss = sparse && i > 0 && i < 18;
          return _json(
              _genreVideo(i, genre: miss ? 'Sports' : 'Music'), request);
        };
        Future<List<MusicTrack>> load() => catalog.getGenreCollection('jazz',
            isCurrent: () => current, continuation: continuation);

        await expectLater(
            load(),
            throwsA(suspended
                ? isA<MusicCatalogException>()
                : isA<MusicDiscoveryIncomplete>()));
        expect(inspected, List.generate(suspended ? 20 : 21, (i) => i));
        expect(searches, [
          ('jazz music', '1'),
          sparse ? ('jazz songs', '1') : ('jazz music', '2'),
        ]);

        healthy = current = true;
        final tracks = await load();
        final end = sparse ? 67 : 50;
        expect(tracks.map((row) => row.videoId), [
          for (var i = 0; i < end; i++)
            if (!sparse || i == 0 || i >= 18) _discoveryId(i),
        ]);
        expect(inspected.skip(suspended ? 20 : 21),
            [for (var i = 18; i < end; i++) i]);
        expect(searches.skip(2), [
          if (suspended) ('jazz music', '2'),
          if (sparse) ...[
            ('jazz songs', '2'),
            ('jazz official music video', '1'),
          ]
        ]);
      });
    }

    for (final blankLast in [true, false]) {
      test(
          'selected genre stops on mixed detail failures (blank last: $blankLast)',
          () async {
        await NetworkProxy.instance
            .initialize(saved: '{"enabled":true}', configureNative: false);
        final continuation = MusicGenreContinuation();
        final inspected = <int>[];
        var retry = false;
        respond = (request) async {
          if (request.url.path == '/api/v1/search') {
            return _json(List.generate(55, (i) => _genreVideo(i)), request);
          }
          final i = indexOf(request);
          inspected.add(i);
          if (!retry) {
            if (i == 1) return _json(incomplete(i), request);
            if (i == 2) {
              return http.Response('{"error":"Video unavailable"}', 410,
                  headers: {'content-type': 'application/json'},
                  request: request);
            }
            if (i >= 3 && i <= 5) {
              if (i.isOdd == blankLast) return _json(incomplete(i), request);
              return http.Response('{"error":"Extractor failure"}', 500,
                  headers: {'content-type': 'application/json'},
                  request: request);
            }
          }
          return _json(_genreVideo(i), request);
        };
        Future<List<MusicTrack>> load() => catalog.getGenreCollection('jazz',
            isCurrent: () => true, continuation: continuation);

        await expectLater(
            load(),
            throwsA(blankLast
                ? isA<MusicDiscoveryIncomplete>()
                : isA<MusicCatalogException>()));
        expect(inspected, [0, 1, 2, 3, 4, 5]);
        retry = true;
        final tracks = await load();
        expect(inspected.skip(6), [for (var i = 3; i < 52; i++) i]);
        expect(tracks.map((track) => track.videoId), [
          _discoveryId(0),
          for (var i = 3; i < 52; i++) _discoveryId(i),
        ]);
        expect(requests.where((r) => r.url.path == '/api/v1/search'),
            hasLength(1));
      });
    }

    test('selected genre retries only the uninterrupted run of incomplete IDs',
        () async {
      await NetworkProxy.instance
          .initialize(saved: '{"enabled":true}', configureNative: false);
      final continuation = MusicGenreContinuation();
      final inspected = <int>[];
      var retry = false;
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(List.generate(53, (i) => _genreVideo(i)), request);
        }
        final i = indexOf(request);
        inspected.add(i);
        final missing = i == 0 || i == 2 || i == 3 || !retry && i == 4;
        return _json(missing ? incomplete(i) : _genreVideo(i), request);
      };
      Future<List<MusicTrack>> load() => catalog.getGenreCollection('jazz',
          isCurrent: () => true, continuation: continuation);

      await expectLater(load(), throwsA(isA<MusicDiscoveryIncomplete>()));
      expect(inspected, [0, 1, 2, 3, 4]);
      retry = true;
      final tracks = await load();
      expect(inspected.skip(5), [for (var i = 2; i < 53; i++) i]);
      expect(tracks.map((track) => track.videoId), [
        _discoveryId(1),
        for (var i = 4; i < 53; i++) _discoveryId(i),
      ]);
    });

    for (final interrupted in [true, false]) {
      test(
          'selected genre keeps a faster peer in rank across pages '
          '(interrupted: $interrupted)', () async {
        final continuation = MusicGenreContinuation();
        final inspected = <int>[];
        final peer = Completer<void>();
        final snapshots = <List<MusicTrack>>[];
        var retry = false;
        respond = (request) async {
          if (request.url.path == '/api/v1/search') {
            final ids = request.url.queryParameters['page'] == '1'
                ? [0, 1]
                : [for (var i = 2; i < 51; i++) i];
            return _json([for (final i in ids) _genreVideo(i)], request);
          }
          final i = indexOf(request);
          inspected.add(i);
          if (!retry && i == 0) {
            await peer.future.timeout(const Duration(seconds: 5));
          }
          final missing = !retry && (i == 0 || interrupted && i > 1);
          return _json(missing ? incomplete(i) : _genreVideo(i), request);
        };
        Future<List<MusicTrack>> load() => catalog.getGenreCollection('jazz',
            isCurrent: () => true,
            continuation: continuation,
            onPartialResults: (rows) {
              snapshots.add(rows);
              if (!peer.isCompleted) peer.complete();
            });

        if (interrupted) {
          await expectLater(load(), throwsA(isA<MusicDiscoveryIncomplete>()));
          expect(inspected, [0, 1, 2, 3]);
          retry = true;
        }
        final tracks = await load();
        final start = interrupted ? 0 : 1;
        expect(tracks.map((track) => track.videoId),
            List.generate(50, (i) => _discoveryId(i + start)));
        expect(snapshots.first.single.videoId, _discoveryId(1));
        expect(snapshots.map((rows) => rows.map((track) => track.videoId)),
            everyElement(contains(_discoveryId(1))));
        expect(inspected, [
          0,
          1,
          if (interrupted) ...[2, 3, 0],
          for (var i = 2; i < 50 + start; i++) i,
        ]);
        expect(requests.where((r) => r.url.path == '/api/v1/search'),
            hasLength(2));
      });
    }

    test('genre preview retains songs before repeated incomplete metadata',
        () async {
      await NetworkProxy.instance
          .initialize(saved: '{"enabled":true}', configureNative: false);
      final failures = <InvidiousServiceError>[];
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(List.generate(8, (i) => _genreVideo(i)), request);
        }
        final i = indexOf(request);
        return _json(i == 0 ? _genreVideo(i) : incomplete(i), request);
      };
      final tracks =
          await catalog.getGenreSongs('jazz', onInstanceFailure: failures.add);
      expect(tracks.single.videoId, _discoveryId(0));
      expect(failures.single, isA<MusicDiscoveryIncomplete>());
      expect(requests, hasLength(5));
      expect((await catalog.getGenreSongs('jazz')).single.videoId,
          _discoveryId(0));
    });

    for (final choco in [false, true]) {
      test('genre incomplete metadata respects normal misses (Choco: $choco)',
          () async {
        await NetworkProxy.instance
            .initialize(saved: '{"enabled":true}', configureNative: false);
        if (choco) {
          const server = Server(url: 'https://yt.chocolatemoo53.com');
          await db.upsertServer(server);
          await db.useServer(server);
        }
        respond = (request) async {
          if (request.url.path == '/api/v1/search') {
            final first = request.url.queryParameters['q'] == 'jazz music' &&
                request.url.queryParameters['page'] == '1';
            return _json(
                first ? List.generate(6, (i) => _genreVideo(i)) : [], request);
          }
          final i = indexOf(request);
          return _json(
              switch (i) {
                2 when !choco => _genreVideo(i, genre: 'Sports'),
                5 => _genreVideo(i),
                _ => incomplete(i),
              },
              request);
        };
        final preview = await catalog.getGenreSongs('jazz');
        expect(preview.single.videoId, _discoveryId(5));
        final collection =
            await catalog.getGenreCollection('jazz', isCurrent: () => true);
        expect(collection.single.videoId, _discoveryId(5));
      });
    }

    test('incomplete recording details keep trusted previews and allow retry',
        () async {
      final failures = <InvidiousServiceError>[];
      var recovered = false;
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json([
            preview(0),
            for (var i = 1; i < 12; i++) _discoveryVideo(i),
          ], request);
        }
        final i = indexOf(request);
        return _json(recovered ? _discoveryVideo(i) : incomplete(i), request);
      };
      Future<List<MusicTrack>> load() => catalog.getDiscoverySongs(
          gridSlotsNeeded: (rows) => 9 - rows.length,
          onInstanceFailure: failures.add);

      final kept = await load();
      expect(kept.single.videoId, _discoveryId(0));
      expect(kept.single.discoveryPreview, isTrue);
      expect(failures.single, isA<MusicDiscoveryIncomplete>());
      expect(requests.skip(1).length, inInclusiveRange(3, 4));
      recovered = true;
      expect(await load(), hasLength(9));
      expect(failures, hasLength(1));
    });

    test('complete details break a run of incomplete recording details',
        () async {
      await NetworkProxy.instance.initialize(
          saved: '{"enabled":true,"host":"127.0.0.1","port":19050}',
          configureNative: false);
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(List.generate(6, (i) => _discoveryVideo(i)), request);
        }
        final i = indexOf(request);
        return _json(
            switch (i) {
              2 => _discoveryVideo(i, genre: 'Sports'),
              5 => _discoveryVideo(i),
              _ => incomplete(i),
            },
            request);
      };
      for (final grid in [false, true]) {
        final start = requests.length;
        final tracks = await catalog.getDiscoverySongs(
            gridSlotsNeeded: grid ? (rows) => 9 - rows.length : null,
            onInstanceFailure: (error) => fail(error.message));
        expect(tracks.single.videoId, _discoveryId(5));
        expect(requests.skip(start), hasLength(7));
      }
    });

    test('ineligible details never trigger incomplete recording warnings',
        () async {
      await NetworkProxy.instance.initialize(
          saved: '{"enabled":true,"host":"127.0.0.1","port":19050}',
          configureNative: false);
      await db.saveFilter(VideoFilter(value: 'Hidden')..hideFromFeed = true);
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(List.generate(4, (i) => _discoveryVideo(i)), request);
        }
        final i = indexOf(request);
        return _json(
            switch (i) {
              0 => {...incomplete(i), 'genre': 'Sports'},
              1 => {...incomplete(i), 'title': '[Deleted video]'},
              2 => {...incomplete(i), 'title': 'Hidden'},
              _ => _discoveryVideo(i),
            },
            request);
      };
      expect(
          (await catalog.getDiscoverySongs()).single.videoId, _discoveryId(3));
    });

    test('checks all 20 rows if playback proofs are sparse', () async {
      final snapshots = <List<MusicTrack>>[];
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(
              [for (var i = 0; i < 24; i++) _discoveryVideo(i)], request);
        }
        final i = indexOf(request);
        return _json(
            _discoveryVideo(i, genre: i < 6 ? 'Sports' : 'Music'), request);
      };
      // The first five music candidates fail the caller's audio checks.
      final tracks = await catalog.getDiscoverySongs(
          includePlaybackWindow: true,
          gridSlotsNeeded: (rows) => 9 - rows.skip(5).length,
          onPartialResults: snapshots.add);
      expect(requests, hasLength(21));
      expect(tracks.map((s) => s.videoId),
          [for (var i = 6; i < 20; i++) _discoveryId(i)]);
      expect(snapshots.last, tracks);
      expect(snapshots.first, hasLength(1));
      expect(() => snapshots.first.clear(), throwsUnsupportedError);
    });

    test('fills nine from one search and grows to three healthy workers',
        () async {
      var active = 0;
      var peak = 0;
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(
              [for (var i = 0; i < 20; i++) _discoveryVideo(i)], request);
        }
        active++;
        if (active > peak) peak = active;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        active--;
        return _json(_discoveryVideo(indexOf(request)), request);
      };
      final tracks = await catalog.getDiscoverySongs(
          includePlaybackWindow: true,
          gridSlotsNeeded: (rows) => 9 - rows.length);
      expect(peak, 3);
      expect(requests, hasLength(10));
      expect(tracks, hasLength(9));
    });

    test(
        'pauses after two timeouts and resumes with one request only on that connection',
        () async {
      var now = DateTime.utc(2026);
      catalog = InvidiousMusicCatalogService(
          api: Service(httpClient: client), now: () => now);
      final failures = <InvidiousServiceError>[];
      var attempts = 0;
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(
              [for (var i = 0; i < 20; i++) _discoveryVideo(i)], request);
        }
        attempts++;
        if (attempts <= 2) throw TimeoutException('metadata stalled');
        return _json(_discoveryVideo(indexOf(request)), request);
      };
      Future<List<MusicTrack>> load() => catalog.getDiscoverySongs(
          includePlaybackWindow: true,
          onInstanceFailure: failures.add,
          gridSlotsNeeded: (rows) => 9 - rows.length);
      await expectLater(load(), throwsA(isA<MusicDiscoveryBackoff>()));
      expect(failures.single.retryAfter, const Duration(seconds: 10));
      expect(attempts, 2);
      final before = requests.length;
      await expectLater(load(), throwsA(isA<MusicDiscoveryBackoff>()));
      expect(requests, hasLength(before));
      now = now.add(const Duration(seconds: 10));
      expect(await load(), hasLength(9));
      expect(attempts, 11);
    });

    test('slow metadata can finish while a spare worker verifies the next song',
        () async {
      final firstPair = Completer<void>();
      final spare = Completer<void>();
      var started = 0;
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(
              [for (var i = 0; i < 3; i++) _discoveryVideo(i)], request);
        }
        started++;
        if (indexOf(request) < 2) {
          await firstPair.future;
        }
        return _json(_discoveryVideo(indexOf(request)), request);
      };
      final load = catalog.getDiscoverySongs(
          includePlaybackWindow: true,
          gridSlotsNeeded: (rows) => 9 - rows.length,
          onPartialResults: (rows) {
            if (!spare.isCompleted && rows.first.videoId == _discoveryId(2)) {
              spare.complete();
            }
          });
      try {
        await spare.future.timeout(const Duration(seconds: 9));
        expect(started, 3);
      } finally {
        firstPair.complete();
      }
      final songs = await load;
      expect(songs.map((s) => s.videoId), List.generate(3, _discoveryId));
      expect(requests, hasLength(4));
    });

    test(
        'partial progress survives a local backoff and other accounts stay independent',
        () async {
      final firstPublished = Completer<void>();
      var attempts = 0;
      final failures = <InvidiousServiceError>[];
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(
              [for (var i = 0; i < 20; i++) _discoveryVideo(i)], request);
        }
        if (request.url.origin == 'https://invidious.example' &&
            ++attempts > 1) {
          await firstPublished.future;
          throw TimeoutException('stalled');
        }
        return _json(_discoveryVideo(indexOf(request)), request);
      };
      Future<List<MusicTrack>> load() => catalog.getDiscoverySongs(
          includePlaybackWindow: true,
          gridSlotsNeeded: (tracks) => 9 - tracks.length,
          onPartialResults: (_) {
            if (!firstPublished.isCompleted) firstPublished.complete();
          },
          onInstanceFailure: failures.add);
      expect((await load()).single.videoId, _discoveryId(0));
      expect(failures.single, isA<MusicDiscoveryBackoff>());
      expect(attempts, 3);
      await setMusicSource();
      expect(await load(), hasLength(9));
      expect(failures, hasLength(1));
    });

    test('keeps the ready prefix, applies cooldown and stays serial on SOCKS',
        () async {
      await NetworkProxy.instance.initialize(
          saved: '{"enabled":true,"host":"127.0.0.1","port":19050}',
          configureNative: false);
      final failures = <InvidiousServiceError>[];
      final pages = <int>[];
      var active = 0;
      var peak = 0;
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(
              [for (var i = 0; i < 20; i++) _discoveryVideo(i)], request);
        }
        active++;
        if (active > peak) peak = active;
        await Future<void>.delayed(Duration.zero);
        active--;
        if (indexOf(request) == 6) {
          return http.Response('Rate limited', 429,
              request: request, headers: {'retry-after': '120'});
        }
        return _json(_discoveryVideo(indexOf(request)), request);
      };
      final result = await catalog.getMoreDiscoverySongs(
          page: 2,
          excludeVideoIds: const {},
          isCurrent: () => true,
          onNextPage: pages.add,
          gridSlotsNeeded: (rows) => 9 - rows.length,
          onInstanceFailure: failures.add,
          onPartialResults: (_) {});
      expect(result, hasLength(6));
      expect(peak, 1);
      expect(failures.single.statusCode, 429);
      expect(failures.single.retryAfter, const Duration(minutes: 2));
      expect(requests, hasLength(8));
    });

    test('cancelling a visible grid stops later requests and publications',
        () async {
      var current = true;
      final snapshots = <List<MusicTrack>>[];
      respond = (request) async => request.url.path == '/api/v1/search'
          ? _json([for (var i = 0; i < 20; i++) _discoveryVideo(i)], request)
          : _json(_discoveryVideo(indexOf(request)), request);
      await expectLater(
          catalog.getInterestSongs('piano',
              includePlaybackWindow: true,
              gridSlotsNeeded: (rows) => 9 - rows.length,
              isCurrent: () => current,
              onPartialResults: (rows) {
                snapshots.add(rows);
                current = false;
              }),
          throwsA(isA<MusicCatalogException>()));
      expect(requests.length, lessThanOrEqualTo(3));
      expect(snapshots, hasLength(1));
    });
  });

  group('Discover continuation', () {
    late List<int> pages;
    late List<List<MusicTrack>> snapshots;
    late List<InvidiousServiceError> failures;
    setUp(() {
      pages = [];
      snapshots = [];
      failures = [];
    });

    Future<List<MusicTrack>> load(
            {String? artist,
            String? interest,
            int page = 2,
            bool Function()? isCurrent}) =>
        catalog.getMoreDiscoverySongs(
            artist: artist,
            interest: interest,
            page: page,
            excludeVideoIds: {_discoveryId(0)},
            isCurrent: isCurrent ?? () => true,
            onNextPage: pages.add,
            onInstanceFailure: failures.add,
            onPartialResults: snapshots.add);

    for (final (artist, interest, query) in [
      (null, null, 'official audio'),
      ('  A & B ', null, 'A & B official audio'),
      (null, 'marimba', 'marimba music'),
    ]) {
      test('continues $query without rechecking earlier songs', () async {
        respond = (request) async {
          if (request.url.path == '/api/v1/search') {
            expect(request.url.queryParameters['q'], query);
            expect(request.url.queryParameters['page'], '3');
            return _json([
              _discoveryVideo(0),
              for (var i = 0; i < 20; i++) _discoveryVideo(i),
            ], request);
          }
          final index =
              int.parse(request.url.pathSegments.last.replaceAll('v', ''));
          return _json(_discoveryVideo(index), request);
        };
        final songs = await load(artist: artist, interest: interest, page: 3);
        expect(songs.map((song) => song.videoId),
            [for (var i = 1; i <= 8; i++) _discoveryId(i)]);
        expect(snapshots, hasLength(8));
        expect(snapshots.last, songs);
        expect(() => snapshots.first.clear(), throwsUnsupportedError);
        expect(pages, [4]);
        expect(failures, isEmpty);
        expect(requests, hasLength(9));
      });
    }

    test('advances through excluded rows and ends without chart fallback',
        () async {
      const instance = Server(url: 'https://yt.chocolatemoo53.com');
      await db.upsertServer(instance);
      await db.useServer(instance);
      respond = (request) async {
        expect(request.url.origin, instance.url);
        expect(request.url.path, '/api/v1/search');
        return _json(
            request.url.queryParameters['page'] == '2'
                ? [_discoveryVideo(0)]
                : [],
            request);
      };
      expect(await load(), isEmpty);
      expect(await load(page: pages.single), isEmpty);
      expect(pages, [3, 1]);
      expect(snapshots, isEmpty);
      expect(requests, hasLength(2));
    });

    test('stops serial playback checks on cooldown and keeps prior songs',
        () async {
      await NetworkProxy.instance.initialize(
          saved: '{"enabled":true,"host":"127.0.0.1","port":19050}',
          configureNative: false);
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(
              [for (var i = 0; i < 20; i++) _discoveryVideo(i)], request);
        }
        if (request.url.pathSegments.last == _discoveryId(1)) {
          return _json(_discoveryVideo(1), request);
        }
        return http.Response('Rate limited', 429,
            request: request, headers: {'retry-after': '120'});
      };
      final songs = await load();
      expect(songs.single.videoId, _discoveryId(1));
      expect(snapshots.single, songs);
      expect(failures.single.retryAfter, const Duration(minutes: 2));
      expect(requests, hasLength(3));
    });

    test('a cancelled search neither advances nor publishes', () async {
      var current = true;
      respond = (request) async {
        current = false;
        return _json([_discoveryVideo(1)], request);
      };
      await expectLater(load(isCurrent: () => current),
          throwsA(isA<MusicCatalogException>()));
      expect(pages, isEmpty);
      expect(snapshots, isEmpty);
      expect(requests, hasLength(1));
    });
  });

  test('For You keeps checking while one detail is slow', () async {
    final release = Completer<void>();
    final thirdReady = Completer<void>();
    final snapshots = <List<String>>[];
    var active = 0;
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json([for (var i = 0; i < 8; i++) _discoveryVideo(i)], request);
      }
      final index =
          int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      expect(++active, lessThanOrEqualTo(2));
      if (index == 1) await release.future;
      active--;
      return _json(_discoveryVideo(index), request);
    };
    final loading = catalog.getDiscoverySongs(
        includePlaybackWindow: true,
        onPartialResults: (songs) {
          snapshots.add(songs.map((song) => song.videoId).toList());
          if (songs.length == 2 && !thirdReady.isCompleted) {
            thirdReady.complete();
          }
        });
    try {
      await thirdReady.future.timeout(const Duration(seconds: 3));
      expect(snapshots[1], [_discoveryId(0), _discoveryId(2)]);
    } finally {
      release.complete();
      await loading;
    }
    expect(snapshots.last, [for (var i = 0; i < 8; i++) _discoveryId(i)]);
    expect(requests, hasLength(9));
  });

  test('For You fills a sparse playback window from the same page', () async {
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json(
            [for (var i = 0; i < 20; i++) _discoveryVideo(i)], request);
      }
      final index =
          int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      return _json(
          _discoveryVideo(index,
              genre: index < 2 || index >= 12 ? 'Music' : 'Sports'),
          request);
    };
    final songs = await catalog.getDiscoverySongs(includePlaybackWindow: true);
    expect(songs.map((song) => song.videoId), [
      for (final i in [0, 1, 12, 13, 14, 15]) _discoveryId(i),
    ]);
    expect(requests, hasLength(17));
  });

  test('For You can check the first eight candidates for playable media',
      () async {
    respond = (request) async => request.url.path == '/api/v1/search'
        ? _json(
            [for (var index = 0; index < 12; index++) _discoveryVideo(index)],
            request)
        : _json(
            _discoveryVideo(
                int.parse(request.url.pathSegments.last.replaceAll('v', ''))),
            request);
    final pool = await catalog.getDiscoverySongs(includePlaybackWindow: true);
    expect(pool.map((song) => song.videoId),
        [for (var index = 0; index < 8; index++) _discoveryId(index)]);
    expect(requests, hasLength(9));
  });

  test('discovery never enriches summaries, details, or recommendations',
      () async {
    final previousService = service;
    final enrichmentRequests = <Uri>[];
    final enrichmentClient = MockClient((request) async {
      enrichmentRequests.add(request.url);
      return _json({
        'titles': [
          {'title': 'Unexpected enrichment'}
        ],
        'thumbnails': [],
      }, request);
    });
    service = Service(httpClient: enrichmentClient);
    addTearDown(() {
      service = previousService;
      enrichmentClient.close();
    });
    await db.saveSetting(SettingsValue(dearrowSettingName, 'true'));
    await db.saveSetting(SettingsValue(dearrowThumbnailsSettingName, 'true'));
    respond = (request) async => request.url.path == '/api/v1/search'
        ? _json([_discoveryVideo(0)], request)
        : _json({
            ..._discoveryVideo(0),
            'recommendedVideos': [_discoveryVideo(1), _discoveryVideo(2)],
          }, request);
    final songs = await catalog.getDiscoverySongs();
    expect(enrichmentRequests, isEmpty);
    expect(songs.single.title, 'Discovered song 0');
    expect(requests, hasLength(2));
  });

  test('empty discovery does not try another feed or catalog', () async {
    expect(await catalog.getDiscoverySongs(), isEmpty);
    expect(requests, hasLength(1));
    expect(requests.single.url.path, '/api/v1/search');
  });

  test('subscription music verification refuses a different selected account',
      () async {
    final earlier = (await db.getCurrentlySelectedServer()).copyWith(id: 'old');
    final current = earlier.copyWith(id: 'new');
    await db.upsertServer(earlier);
    await db.useServer(earlier);
    await db.upsertServer(current);
    await db.useServer(current);
    final uploads = [Video.fromJson(_song())];
    await expectLater(
        catalog.getSubscriptionSongs(uploads, expectedServer: earlier),
        throwsA(isA<MusicCatalogException>()));
    expect(requests, isEmpty);
  });

  test('artist mixes verify interleaved unique uploads and then related songs',
      () async {
    const second = 'UC1234567890123456789012';
    const missing = 'UC2345678901234567890123';
    const related = 'UC3456789012345678901234';
    respond = (request) async {
      final path = request.url.path;
      if (path == '/api/v1/channels/$missing') {
        return http.Response('{"error":"Channel unavailable"}', 404,
            request: request, headers: {'content-type': 'application/json'});
      }
      if (path == '/api/v1/channels/$_channelId' ||
          path == '/api/v1/channels/$second') {
        return _json({
          ..._channel(),
          'authorId': request.url.pathSegments.last,
        }, request);
      }
      if (path == '/api/v1/channels/$_channelId/videos') {
        return _json({
          'videos': [
            _discoveryVideo(1),
            _discoveryVideo(3),
            _discoveryVideo(4)..remove('authorId'),
            _discoveryVideo(6),
          ],
        }, request);
      }
      if (path == '/api/v1/channels/$second/videos') {
        return _json({
          'videos': [
            for (final index in [2, 4, 5])
              {..._discoveryVideo(index), 'authorId': second},
          ],
        }, request);
      }
      expect(path, startsWith('/api/v1/videos/'));
      final index =
          int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      return _json({
        ..._discoveryVideo(index, genre: index == 9 ? 'Education' : 'Music'),
        'authorId': switch (index) {
          1 || 3 => _channelId,
          2 || 4 || 5 => second,
          7 || 8 => related,
          _ => missing,
        },
        'recommendedVideos': [
          if (index == 1)
            for (final id in [3, 7, 9]) _discoveryVideo(id),
          if (index == 2)
            for (final id in [7, 8, 10]) _discoveryVideo(id),
        ],
      }, request);
    };

    final songs = await catalog.getArtistMixSongs(
        [_channelId, missing, '/channel/$_channelId', second]);
    expect(songs.map((song) => song.videoId), [
      for (final index in [1, 2, 3, 4, 5, 7, 8]) _discoveryId(index)
    ]);
    expect(requests.map((request) => request.url.path), [
      '/api/v1/channels/$_channelId',
      '/api/v1/channels/$_channelId/videos',
      '/api/v1/channels/$missing',
      '/api/v1/channels/$second',
      '/api/v1/channels/$second/videos',
      for (final index in [1, 2, 3, 4, 5, 6, 7, 9, 8, 10])
        '/api/v1/videos/${_discoveryId(index)}',
    ]);
  });

  for (final (origin, acceptsMissingCategory) in [
    ('https://yt.chocolatemoo53.com', true),
    ('https://eu.yt.chocolatemoo53.com', true),
    ('https://yt.chocolatemoo53.com.example', false),
  ]) {
    test('queue catalog verifies missing Music categories on $origin',
        () async {
      const artistId = 'UC_kRDKYrUlrbtrSiyu5Tflg';
      const publisherId = 'UCKHFvArwRwQU2VbRjMpaVGw';
      const directId = 'FGBhQbmPwH8';
      const relatedId = 'a5uQMwRMHcs';
      final instance = Server(url: origin);
      await db.upsertServer(instance);
      await db.useServer(instance);
      await db.saveFilter(
          VideoFilter(value: 'Hidden recording')..hideFromFeed = true);

      final rejected = [
        {'genre': 'Entertainment'},
        {'authorVerified': false},
        {'title': 'A behind-the-scenes interview'},
        {'isListed': false},
        {'liveNow': true},
        {'isUpcoming': true},
        {'title': 'Daft Punk - Hidden recording (Official Video)'},
      ];
      Map<String, Object?> recording(String id,
              {String title = 'Daft Punk - Instant Crush (Official Video)',
              String authorId = publisherId}) =>
          {
            ..._song(id: id),
            'title': title,
            'author': authorId == artistId ? 'Daft Punk' : 'DaftPunkVEVO',
            'authorId': authorId,
            'authorVerified': true,
            'genre': '',
            'isListed': true,
          };
      final lane = [
        _song(id: relatedId),
        for (var i = 0; i < rejected.length; i++) _discoveryVideo(i),
      ];
      respond = (request) async {
        expect(request.url.origin, origin);
        final path = request.url.path;
        if (path == '/api/v1/channels/$artistId') {
          return _json({..._channel(), 'authorId': artistId}, request);
        }
        if (path == '/api/v1/channels/$artistId/videos') {
          return _json({
            'videos': [
              recording(directId, authorId: artistId),
              recording(_discoveryId(8), authorId: artistId),
            ],
          }, request);
        }
        expect(path, startsWith('/api/v1/videos/'));
        final id = request.url.pathSegments.last;
        return _json(
            switch (id) {
              _songId => {..._song(), 'recommendedVideos': lane},
              directId => {
                  ...recording(id,
                      title: 'Daft Punk - One More Time (Official Video)',
                      authorId: artistId),
                  'recommendedVideos': lane,
                },
              relatedId => recording(id),
              _ => {
                  ...recording(id),
                  if (id != _discoveryId(8))
                    ...rejected[int.parse(id.substring(10))],
                },
            },
            request);
      };

      final mix = await catalog.getArtistMixSongs([artistId]);
      expect(mix.map((song) => song.videoId),
          acceptsMissingCategory ? [directId, relatedId] : isEmpty);
      final radio = await catalog.getRelatedToSong(
          Video(videoId: _songId, isListed: true),
          isCurrent: () => true);
      expect(radio.map((song) => song.videoId),
          acceptsMissingCategory ? [relatedId] : isEmpty);
    });
  }

  test('related preflight keeps both trailing candidates in the bounded lane',
      () async {
    await setMusicSource();
    final seed = Video(videoId: _discoveryId(0), isListed: true);
    final lastDetailsStarted = Completer<void>();
    final resumeDetails = Completer<void>();
    final lane = [
      for (var index = 1; index <= 9; index++) _discoveryVideo(index)
    ];
    respond = (request) async {
      expect(request.url.origin, musicPrimary.url);
      final id = request.url.pathSegments.last;
      if (id == seed.videoId) {
        return _json(
            {..._discoveryVideo(0), 'recommendedVideos': lane}, request);
      }
      final index = int.parse(id.substring(10));
      expect(index, inInclusiveRange(1, 8));
      if (index == 7) {
        lastDetailsStarted.complete();
        await resumeDetails.future;
      }
      return _json(_discoveryVideo(index), request);
    };
    final limited =
        await catalog.getRelatedToSongs([seed], isCurrent: () => true);
    expect(limited.map((song) => song.videoId),
        [for (var index = 1; index <= 6; index++) _discoveryId(index)]);
    final partial = <List<String>>[];
    var progress = 0;
    final loading = catalog.getRelatedToSong(seed,
        includePlaybackWindow: true,
        isCurrent: () => true,
        onProgress: () => progress++,
        onPartialResults: (tracks) =>
            partial.add(tracks.map((track) => track.videoId).toList()));
    await lastDetailsStarted.future;
    try {
      expect(progress, 4); // The seed and three bounded detail batches.
      expect(partial, [
        for (final count in [2, 4, 6])
          [for (var index = 1; index <= count; index++) _discoveryId(index)],
      ]);
    } finally {
      resumeDetails.complete();
    }
    final expanded = await loading;
    expect(progress, 5);
    expect(partial.last,
        [for (var index = 1; index <= 8; index++) _discoveryId(index)]);
    expect(expanded.map((song) => song.videoId),
        [for (var index = 1; index <= 8; index++) _discoveryId(index)]);
    expect(requests.map((request) => request.url.pathSegments.last), [
      for (final count in [6, 8]) ...[
        seed.videoId,
        for (var index = 1; index <= count; index++) _discoveryId(index),
      ],
    ]);
  });

  for (final byArtist in [false, true]) {
    test(
        'song radio excludes queued rows before catalog limits (artist=$byArtist)',
        () async {
      await setMusicSource();
      final seed = Video(
          videoId: _discoveryId(0),
          watchSource: WatchVideoAccount.fromServer(musicBackup));
      final queued = {for (var i = 1; i <= 8; i++) _discoveryId(i)};
      final lane = [for (var i = 1; i <= 9; i++) _discoveryVideo(i)];
      respond = (request) async {
        expect(request.url.origin, musicBackup.url);
        final path = request.url.path;
        if (path == '/api/v1/channels/$_channelId') {
          return _json(_channel(), request);
        }
        if (path == '/api/v1/channels/$_channelId/videos') {
          return _json({'videos': lane}, request);
        }
        if (path.endsWith(seed.videoId)) {
          return _json(
              {..._discoveryVideo(0), 'recommendedVideos': lane}, request);
        }
        if (path.endsWith(_discoveryId(9))) {
          return _json({
            ..._discoveryVideo(9),
            if (byArtist)
              'recommendedVideos': [
                ...lane,
                _discoveryVideo(10),
              ],
          }, request);
        }
        expect(path, '/api/v1/videos/${_discoveryId(10)}');
        return _json(_discoveryVideo(10), request);
      };

      final songs = byArtist
          ? await catalog.getSongRadioArtistSongs(_channelId,
              seed: seed,
              excludeVideoIds: queued,
              isCurrent: () => true,
              onInstanceFailure: () => fail('Unexpected refusal'))
          : await catalog.getRelatedToSong(seed,
              excludeVideoIds: queued, isCurrent: () => true);
      expect(songs.map((song) => song.videoId), [
        _discoveryId(9),
        if (byArtist) _discoveryId(10),
      ]);
      expect(requests.map((request) => request.url.path), [
        if (byArtist) ...[
          '/api/v1/channels/$_channelId',
          '/api/v1/channels/$_channelId/videos',
        ] else
          '/api/v1/videos/${seed.videoId}',
        '/api/v1/videos/${_discoveryId(9)}',
        if (byArtist) '/api/v1/videos/${_discoveryId(10)}',
      ]);
    });
  }

  test(
      'catalog radio artist fallback reports access refusal after partial work',
      () async {
    final fallbackStarted = Completer<void>();
    final resumeFallback = Completer<void>();
    respond = (request) async {
      final path = request.url.path;
      if (path == '/api/v1/channels/$_channelId') {
        return _json(_channel(), request);
      }
      if (path == '/api/v1/channels/$_channelId/videos') {
        return _json({
          'videos': [_discoveryVideo(1)]
        }, request);
      }
      if (path.endsWith(_discoveryId(1))) {
        return _json({
          ..._discoveryVideo(1),
          'recommendedVideos': [
            _discoveryVideo(2),
            _discoveryVideo(3),
            _discoveryVideo(4),
          ],
        }, request);
      }
      if (path.endsWith(_discoveryId(2))) {
        fallbackStarted.complete();
        await resumeFallback.future;
        return _json(_discoveryVideo(2), request);
      }
      expect(path, '/api/v1/videos/${_discoveryId(3)}');
      throw const NerdVpnAccessRequired('rateLimited');
    };
    var refusals = 0;
    var progress = 0;
    final partial = <List<String>>[];
    final loading = catalog.getSongRadioArtistSongs(_channelId,
        seed: Video(videoId: _discoveryId(0)),
        excludeVideoIds: const {},
        isCurrent: () => true,
        onInstanceFailure: () => refusals++,
        onProgress: () => progress++,
        onPartialResults: (tracks) =>
            partial.add(tracks.map((track) => track.videoId).toList()));
    await fallbackStarted.future;
    try {
      expect(progress, 2); // The upload list and direct details.
      expect(partial, [
        [_discoveryId(1)]
      ]);
    } finally {
      resumeFallback.complete();
    }
    final tracks = await loading;
    expect(partial, [
      [_discoveryId(1)],
      [_discoveryId(1), _discoveryId(2)],
    ]);
    expect(tracks.map((track) => track.videoId),
        [_discoveryId(1), _discoveryId(2)]);
    expect(refusals, 1);
    expect(
        progress, 2); // A rejected batch does not renew the inactivity limit.
    expect(requests.last.url.path, '/api/v1/videos/${_discoveryId(3)}');
  });

  test('related music shares the verification budget across learned seeds',
      () async {
    final lanes = [
      [0, 1, 2, 10, 10, 11, 12, 13, 14, 15, 16, 17],
      [18, 10, 19, 20],
      [21, 22, 23],
    ];
    respond = (request) async {
      final index =
          int.parse(request.url.pathSegments.last.replaceAll('v', ''));
      return _json({
        ..._discoveryVideo(index,
            genre: index == 10 || index == 18 ? 'Sports' : 'Music'),
        if (index < lanes.length)
          'recommendedVideos': [
            for (final id in lanes[index]) _discoveryVideo(id)
          ],
      }, request);
    };

    final songs = await catalog.getRelatedSongs([
      _discoveryId(0),
      'invalid',
      _discoveryId(0),
      _discoveryId(1),
      _discoveryId(2),
      _discoveryId(3),
    ]);

    expect(songs.map((song) => song.videoId), [
      for (final id in [21, 11, 22, 12, 19, 23]) _discoveryId(id)
    ]);
    expect(requests.map((request) => request.url.host).toSet(),
        {'invidious.example'});
    expect(requests.map((request) => request.url.path), [
      for (final id in [0, 1, 2, 10, 18, 21, 11, 22, 12, 19, 23])
        '/api/v1/videos/${_discoveryId(id)}',
    ]);
  });

  test('related music ignores lanes returned for another recording', () async {
    respond = (request) async => _json({
          ..._discoveryVideo(1),
          'recommendedVideos': [_discoveryVideo(2)],
        }, request);

    await expectLater(catalog.getRelatedSongs([_discoveryId(0)]),
        throwsA(isA<MusicCatalogException>()));
    expect(requests.single.url.path, '/api/v1/videos/${_discoveryId(0)}');
  });

  test('related music cancellation stops the remaining lanes and details',
      () async {
    var current = true;
    respond = (request) async {
      current = false;
      return _json({
        ..._discoveryVideo(0),
        'recommendedVideos': [_discoveryVideo(2)],
      }, request);
    };

    await expectLater(
        catalog.getRelatedSongs([_discoveryId(0), _discoveryId(1)],
            isCurrent: () => current),
        throwsA(isA<MusicCatalogException>()));
    expect(requests.single.url.path, '/api/v1/videos/${_discoveryId(0)}');
  });

  test('related music stops when the instance rate-limits a seed request',
      () async {
    respond =
        (request) async => http.Response('Rate limited', 429, request: request);

    await expectLater(
        catalog.getRelatedSongs([_discoveryId(0), _discoveryId(1)]),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.isRateLimited, 'isRateLimited', isTrue)));
    expect(requests.single.url.path, '/api/v1/videos/${_discoveryId(0)}');
  });

  for (final native in [false, true]) {
    test('song radio keeps the partial lane after cooldown (native=$native)',
        () async {
      respond = (request) async {
        final id = request.url.pathSegments.last;
        if (id == _discoveryId(0)) {
          return _json({
            ..._discoveryVideo(0),
            'recommendedVideos': [
              for (final index in [1, 2, 3]) _discoveryVideo(index),
            ],
          }, request);
        }
        if (id == _discoveryId(1)) return _json(_discoveryVideo(1), request);
        expect(id, _discoveryId(2));
        if (native) throw const NerdVpnAccessRequired('rateLimited');
        return http.Response('Rate limited', 429,
            request: request, headers: {'retry-after': '120'});
      };

      final songs = await loadMusicSongRadio(
          Video(
              videoId: _discoveryId(0),
              authorId: _channelId,
              musicMetadata:
                  const MusicMetadata(title: 'Seed', artist: 'Test artist')),
          catalog: catalog,
          isCurrent: () => true,
          eligible: (tracks) => tracks);

      expect(songs.map((song) => song.videoId),
          [_discoveryId(0), _discoveryId(1)]);
      expect(requests.map((request) => request.url.path), [
        for (final index in [0, 1, 2]) '/api/v1/videos/${_discoveryId(index)}',
      ]);
      expect(requests.map((request) => request.url.host).toSet(),
          {'invidious.example'});
    });
  }

  test('song search omits hidden matches and keeps other results', () async {
    await db.saveFilter(
        VideoFilter(value: 'Discovered song 0')..hideFromFeed = true);
    await db.saveFilter(VideoFilter(value: 'Discovered song 1'));
    respond = (request) async => _json(
        [_discoveryVideo(0), _discoveryVideo(1), _discoveryVideo(2)], request);

    for (final type in [
      MusicCatalogSearchType.all,
      MusicCatalogSearchType.songs
    ]) {
      final page = await catalog.searchPage('Discovered', type, 1);
      expect(
          page.hits.map((hit) => hit.id), [_discoveryId(1), _discoveryId(2)]);
      expect(page.rawCount, 3);
      expect(page.rawKeys, hasLength(3));
    }
    final songs = await catalog.searchSongs('Discovered');
    expect(
        songs.map((song) => song.videoId), [_discoveryId(1), _discoveryId(2)]);
  });

  test('discovery preserves user content filters before fetching details',
      () async {
    await db.saveFilter(
        VideoFilter(value: 'Discovered song 0')..hideFromFeed = true);
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json([_discoveryVideo(0), _discoveryVideo(1)], request);
      }
      expect(request.url.pathSegments.last, _discoveryId(1));
      return _json(_discoveryVideo(1), request);
    };
    expect((await catalog.getDiscoverySongs()).single.videoId, _discoveryId(1));
    expect(requests, hasLength(2));
  });

  test('discovery keeps verified partial results after a detail failure',
      () async {
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json([_discoveryVideo(0), _discoveryVideo(1)], request);
      }
      return request.url.path.endsWith(_discoveryId(0))
          ? http.Response('Unavailable', 503, request: request)
          : _json(_discoveryVideo(1), request);
    };
    expect((await catalog.getDiscoverySongs()).single.videoId, _discoveryId(1));
    expect(requests, hasLength(3));
  });

  test(
      'discovery stops after a rate limit without Retry-After on a serial route',
      () async {
    await NetworkProxy.instance.initialize(
        saved: '{"enabled":true,"host":"127.0.0.1","port":19050}',
        configureNative: false);
    respond = (request) async => request.url.path == '/api/v1/search'
        ? _json([_discoveryVideo(0), _discoveryVideo(1)], request)
        : http.Response('Rate limited', 429, request: request);

    await expectLater(
        catalog.getDiscoverySongs(), throwsA(isA<MusicCatalogException>()));
    expect(requests.map((request) => request.url.path),
        ['/api/v1/search', '/api/v1/videos/${_discoveryId(0)}']);
  });

  test(
      'discovery retains verified tracks without starting another batch '
      'after a server cooldown', () async {
    respond = (request) async {
      if (request.url.path == '/api/v1/search') {
        return _json(
            [for (var index = 0; index < 8; index++) _discoveryVideo(index)],
            request);
      }
      final id = request.url.pathSegments.last;
      final index = int.parse(id.substring(10));
      return index == 2
          ? http.Response('Unavailable', 503,
              request: request, headers: {'retry-after': '60'})
          : _json(_discoveryVideo(index), request);
    };

    final songs = await catalog.getDiscoverySongs();
    expect(songs.map((song) => song.videoId),
        [_discoveryId(0), _discoveryId(1), _discoveryId(3)]);
    expect(
        requests.skip(1).map((request) => request.url.pathSegments.last),
        unorderedEquals([
          for (var index = 0; index < 4; index++) _discoveryId(index),
        ]));
  });

  test('discovery also applies filters to authoritative full titles', () async {
    await db
        .saveFilter(VideoFilter(value: 'Blocked title')..hideFromFeed = true);
    respond = (request) async => request.url.path == '/api/v1/search'
        ? _json([_discoveryVideo(0)], request)
        : _json({..._discoveryVideo(0), 'title': 'Blocked title'}, request);
    expect(await catalog.getDiscoverySongs(), isEmpty);
    expect(requests, hasLength(2));
  });

  test('discovery omits a recording that became private after search',
      () async {
    respond = (request) async => request.url.path == '/api/v1/search'
        ? _json([_discoveryVideo(0)], request)
        : _json({..._discoveryVideo(0), 'title': '[Private video]'}, request);
    expect(await catalog.getDiscoverySongs(), isEmpty);
    expect(requests, hasLength(2));
  });

  test('discovery preserves connection failure when no tracks are verified',
      () async {
    respond = (request) async => request.url.path == '/api/v1/search'
        ? _json([_discoveryVideo(0), _discoveryVideo(1)], request)
        : http.Response('Unavailable', 503, request: request);
    await expectLater(catalog.getDiscoverySongs(),
        throwsA(isA<MusicCatalogConnectionFailure>()));
    expect(requests, hasLength(3));
  });

  test('discovery returns empty after successful nonmusic inspections',
      () async {
    respond = (request) async => request.url.path == '/api/v1/search'
        ? _json([_discoveryVideo(0), _discoveryVideo(1)], request)
        : request.url.path.endsWith(_discoveryId(0))
            ? _json(_discoveryVideo(0, genre: null), request)
            : _json({
                ..._discoveryVideo(1),
                'premiereTimestamp':
                    DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
              }, request);
    expect(await catalog.getDiscoverySongs(), isEmpty);
    expect(requests, hasLength(3));
  });

  test('discovery does not call partial failures an empty music catalog',
      () async {
    respond = (request) async => request.url.path == '/api/v1/search'
        ? _json([_discoveryVideo(0), _discoveryVideo(1)], request)
        : request.url.path.endsWith(_discoveryId(0))
            ? _json(_discoveryVideo(0, genre: 'Sports'), request)
            : http.Response('Unavailable', 503, request: request);
    await expectLater(
        catalog.getDiscoverySongs(), throwsA(isA<MusicCatalogException>()));
    expect(requests, hasLength(3));
  });

  for (final route in ['https', 'socks', 'onion']) {
    test('discovery bounds metadata concurrency on $route', () async {
      if (route == 'socks') {
        await NetworkProxy.instance.initialize(
            saved: '{"enabled":true,"host":"127.0.0.1","port":19050}',
            configureNative: false);
      } else if (route == 'onion') {
        const onion = Server(url: 'http://music-instance.onion');
        await db.upsertServer(onion);
        await db.useServer(onion);
        // Mock transport is used; no real onion routing is attempted.
      }
      var active = 0;
      var maximum = 0;
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(
              [for (var index = 0; index < 8; index++) _discoveryVideo(index)],
              request);
        }
        active++;
        if (active > maximum) maximum = active;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        active--;
        return _json(
            _discoveryVideo(
                int.parse(request.url.pathSegments.last.replaceAll('v', ''))),
            request);
      };
      expect(await catalog.getDiscoverySongs(), hasLength(6));
      expect(maximum, route == 'https' ? 2 : 1);
      expect(requests, hasLength(7));
    });
  }

  for (final phase in ['search', 'details']) {
    test(
        'discovery stops further requests when its owner cancels during $phase',
        () async {
      var current = true;
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          if (phase == 'search') current = false;
          return _json(
              [for (var index = 0; index < 8; index++) _discoveryVideo(index)],
              request);
        }
        current = false;
        return _json(
            _discoveryVideo(
                int.parse(request.url.pathSegments.last.replaceAll('v', ''))),
            request);
      };
      await expectLater(catalog.getDiscoverySongs(isCurrent: () => current),
          throwsA(isA<MusicCatalogException>()));
      expect(requests.length, lessThanOrEqualTo(phase == 'search' ? 1 : 3));
    });
  }

  for (final change in ['server', 'profile', 'proxy']) {
    test('discovery stops metadata batches after a $change change', () async {
      var changed = false;
      respond = (request) async {
        if (request.url.path == '/api/v1/search') {
          return _json(
              [for (var index = 0; index < 8; index++) _discoveryVideo(index)],
              request);
        }
        if (!changed) {
          changed = true;
          if (change == 'server') {
            const other = Server(url: 'https://other.example');
            await db.upsertServer(other);
            await db.useServer(other);
          } else if (change == 'proxy') {
            await NetworkProxy.instance.initialize(
                saved: '{"enabled":true,"host":"127.0.0.1","port":19050}',
                configureNative: false);
          } else {
            // Replace the database identity while retaining the selected URL.
            final previous = db;
            db = await SembastSqfDb.createInMemory();
            await db
                .upsertServer(const Server(url: 'https://invidious.example'));
            addTearDown(previous.close);
          }
        }
        return _json(
            _discoveryVideo(
                int.parse(request.url.pathSegments.last.replaceAll('v', ''))),
            request);
      };
      await expectLater(
          catalog.getDiscoverySongs(), throwsA(isA<MusicCatalogException>()));
      expect(requests.length, lessThanOrEqualTo(3));
      expect(
          requests.every((request) => request.url.host == 'invidious.example'),
          isTrue);
    });
  }

  for (final origin in [
    'https://invidious.nerdvpn.de',
    'https://custom.example',
  ]) {
    test('catalog requests retain $origin and its account context', () async {
      final account = Server(url: origin, id: 'music-account', customHeaders: {
        'X-Instance-Access': 'fixture-access',
      });
      await db.upsertServer(account);
      await db.useServer(account);
      respond = (request) async {
        expect(request.url.origin, origin);
        expect(request.headers['X-Instance-Access'], 'fixture-access');
        expect(
            GatewayRequestContext.tryParse(
                    request.headers[gatewayContextHeader]!)!
                .key,
            GatewayRequestContext.forAccount(
                    account.profileId, account.accountId, origin)!
                .key);
        switch (request.url.path) {
          case '/api/v1/search':
            return _json(
                switch (request.url.queryParameters['type']) {
                  'channel' => [_channel()],
                  'playlist' => [_playlist()],
                  _ => [_song()],
                },
                request);
          case '/api/v1/videos/$_songId':
            return _json({..._song(), 'genre': 'Music'}, request);
          case '/api/v1/channels/$_channelId':
            return _json(_channel(), request);
          case '/api/v1/channels/$_channelId/videos':
            expect(request.url.queryParameters['sort_by'], 'popular');
            return _json({
              'videos': [_song()]
            }, request);
          case '/api/v1/playlists/$_playlistId':
            final page = int.parse(request.url.queryParameters['page']!);
            return _json(
                _playlist(songs: [
                  if (page == 1) _song(index: 0),
                  _song(index: page),
                ]),
                request);
          default:
            fail('Unexpected catalog endpoint: ${request.url.path}');
        }
      };

      final songs = await catalog.searchSongs('Test song');
      expect(songs.single.artists, ['Test artist']);
      final converted = songs.single.toVideo();
      expect(songs.single.thumbnails, isEmpty);
      expect(converted.musicMetadata!.thumbnails, isEmpty);
      expect(converted.videoThumbnails.single.url, contains('/vi/$_songId/'));
      expect(songs.single.artistLinks.single.id, _channelId);
      expect(await catalog.searchArtists('Test artist'), hasLength(1));
      expect(await catalog.searchPlaylists('Test playlist'), hasLength(1));
      expect((await catalog.getSong(_songId)).videoId, _songId);
      expect((await catalog.getDiscoverySongs()).single.videoId, _songId);
      expect((await catalog.getArtist(_channelId)).songs, hasLength(1));
      final collection = await catalog.getPlaylist('VL$_playlistId');
      // Repeated recordings are distinct playlist occurrences.
      expect(collection.tracks.map((track) => track.videoId),
          [_songId, _songId, _songId]);
      expect(requests, hasLength(11));
      expect(requests.every((request) => request.url.origin == origin), isTrue);
    });
  }

  test('exclusive catalog identities cannot enter supported endpoints', () {
    for (final call in <Future<Object> Function()>[
      () => catalog.getSong('MPREalbum'),
      () => catalog.getArtist('FEmusic_charts'),
      () => catalog.getPlaylist('MPREalbum'),
      () => catalog.getPlaylist('FEmusic_new_releases_albums'),
      () => catalog.getPlaylist('FEmusic_moods_and_genres'),
    ]) {
      expect(call, throwsA(isA<MusicCatalogException>()));
    }
    expect(requests, isEmpty);
  });

  test('saved RD mixes use the standard mixes endpoint without pagination',
      () async {
    const mixId = 'RD$_songId';
    respond = (request) async {
      expect(request.url.path, '/api/v1/mixes/$mixId');
      expect(request.url.queryParameters, isNot(contains('page')));
      expect(request.url.queryParameters, isNot(contains('continuation')));
      return _json({
        'mixId': mixId,
        'title': 'Test mix',
        'videos': [
          {..._song(index: 0), 'title': 'First occurrence'},
          {..._song(index: 1), 'title': 'Second occurrence'},
        ],
      }, request);
    };
    final collection = await catalog.getPlaylist(mixId);
    expect(collection.title, 'Test mix');
    expect(collection.tracks.map((track) => track.title),
        ['First occurrence', 'Second occurrence']);
    expect(requests, hasLength(1));
  });

  test(
      'live mix continuation keeps its originating Invidious account and filters',
      () async {
    const mixId = 'RD$_songId';
    final next = _discoveryId(1);
    await setMusicSource();
    await db.useServer(musicBackup);
    respond = (request) async {
      expect(request.url.path, '/api/v1/mixes/$mixId');
      expect(request.url.origin, musicPrimary.url);
      expect(request.headers['x-activity-account'], 'music');
      final cursor = request.url.queryParameters['continuation'];
      expect(request.url.queryParameters, isNot(contains('page')));
      return _json({
        'mixId': mixId,
        'title': 'Test mix',
        'videos': [
          _song(),
          if (cursor == _songId) ...[
            _song(id: next),
            {..._song(id: _discoveryId(2)), 'title': 'Hide this track'},
            {
              ..._song(id: _discoveryId(3)),
              'title': Video.privatePlaceholderTitle
            },
          ],
        ],
      }, request);
    };
    final collection = await catalog.getPublicPlaylistProgressively(mixId,
        onProgress: (_) {}, isCurrent: () => true);
    expect(requests, hasLength(1));
    await db
        .saveFilter(VideoFilter(value: 'Hide this track')..hideFromFeed = true);
    final followUp =
        await collection.continueMix!(_songId, isCurrent: () => true);
    expect(followUp.map((video) => video.videoId),
        [_songId, next, _discoveryId(2)]);
    expect(followUp[1].watchSource, collection.catalogAccount);
    expect(followUp.last.filtered && followUp.last.filterHide, isTrue);
    expect(requests.last.url.queryParameters['continuation'], _songId);

    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.music,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(musicBackup)));
    await expectLater(collection.continueMix!(_songId, isCurrent: () => true),
        throwsA(isA<MusicPlaylistAccessChanged>()));
    expect(requests, hasLength(2));
  });

  test('mismatched mix metadata is rejected', () async {
    respond = (request) async => _json({
          'mixId': 'RDother_mix',
          'title': 'Wrong mix',
          'videos': [_song()],
        }, request);
    await expectLater(catalog.getPlaylist('RD$_songId'),
        throwsA(isA<InvidiousServiceError>()));
    expect(requests, hasLength(1));
  });

  test('an instance failure never retries the direct catalog', () async {
    respond = (request) async => http.Response('Unavailable', 503,
        request: request, headers: {'content-type': 'text/plain'});
    await expectLater(
        catalog.searchSongs('song'), throwsA(isA<InvidiousServiceError>()));
    expect(requests.single.url.host, 'invidious.example');
  });

  for (final interactive in [false, true]) {
    test('song lookup rejects another recording, interactive=$interactive',
        () async {
      respond = (request) async =>
          _json({..._song(), 'videoId': 'aaaaaaaaaaa'}, request);
      await expectLater(
          catalog.getSong(_songId,
              loadObserver: interactive
                  ? VideoLoadObserver(
                      isCurrent: () => true,
                      onRetry: () {
                        fail('Wrong-recording metadata must not be retried');
                      })
                  : null),
          throwsA(isA<MusicCatalogException>()));
      expect(requests, hasLength(1));
    });
  }

  test('interactive song links retry metadata through the same instance',
      () async {
    catalog = InvidiousMusicCatalogService(
        api: Service(httpClient: client, wait: (_) async {}));
    var retries = 0;
    respond = (request) async => requests.length == 1
        ? http.Response('{"error":"Temporarily unavailable"}', 503,
            request: request, headers: {'content-type': 'application/json'})
        : _json(_song(), request);
    final song = await catalog.getSong(_songId,
        loadObserver:
            VideoLoadObserver(isCurrent: () => true, onRetry: () => retries++));

    expect(song.videoId, _songId);
    expect(song.playbackVideo?.videoId, _songId);
    expect(song.playbackVideo?.formatStreams, isNotNull);
    expect(song.playbackVideo?.adaptiveFormats, isNotNull);
    expect(song.playbackVideo?.playbackConnection?.server.url,
        'https://invidious.example');
    expect(song.playbackVideo?.backendPlayback, isNull);
    expect(song.playbackVideo?.playbackSourceId, isNotNull);
    expect(song.toVideo().formatStreams, isNull);
    expect(song.toVideo().backendPlayback, isNull);
    expect(song.toVideo().playbackConnection, isNull);
    expect(song.toVideo().playbackSourceId, isNull);
    expect(retries, 1);
    expect(requests, hasLength(2));
    expect(requests.last.url, requests.first.url);
    expect(requests.last.headers, requests.first.headers);
    expect(requests.last.url.host, 'invidious.example');
    expect(requests.last.url.queryParameters['local'], 'true');
  });

  test('leaving an interactive song link stops its scheduled metadata retry',
      () async {
    var current = true;
    catalog = InvidiousMusicCatalogService(
        api: Service(
            httpClient: client,
            wait: (_) async {
              current = false;
            }));
    respond = (request) async => http.Response(
        '{"error":"Temporarily unavailable"}', 503,
        request: request, headers: {'content-type': 'application/json'});

    await expectLater(
        catalog.getSong(_songId,
            loadObserver:
                VideoLoadObserver(isCurrent: () => current, onRetry: () {})),
        throwsA(isA<StateError>()));
    expect(requests, hasLength(1));
  });

  test('song links retain the recovered backend for immediate playback',
      () async {
    final selector = BackendSelector('ROUTE',
        const [BackendOption('first', 'First'), BackendOption('next', 'Next')],
        automaticFallback: true);
    final selected =
        selector.withSelection(await db.getCurrentlySelectedServer(), 'first');
    await db.upsertServer(selected);
    catalog = InvidiousMusicCatalogService(
        api: Service(httpClient: client, wait: (_) async {}));
    respond = (request) async => request.headers['Cookie'] == 'ROUTE=first'
        ? http.Response('{"error":"Temporarily unavailable"}', 503,
            request: request, headers: {'content-type': 'application/json'})
        : _json(_song(), request);

    final song = await catalog.getSong(_songId,
        loadObserver: VideoLoadObserver(isCurrent: () => true, onRetry: () {}));
    final playback = song.playbackVideo!.backendPlayback!;
    expect(requests, hasLength(3));
    expect(playback.server.backendSelector!.selectedValue(playback.server),
        'next');
    expect(playback.retries, 1);
    expect(playback.matches(await db.getCurrentlySelectedServer()), isTrue);
    expect(song.toVideo().backendPlayback, isNull);
  });

  test('noninteractive song lookups do not add the interactive retry',
      () async {
    respond = (request) async => http.Response(
        '{"error":"Temporarily unavailable"}', 503,
        request: request, headers: {'content-type': 'application/json'});
    await expectLater(
        catalog.getSong(_songId), throwsA(isA<InvidiousServiceError>()));
    expect(requests, hasLength(1));
  });

  test('an artist lookup rejects another channel before loading songs',
      () async {
    respond = (request) async =>
        _json({..._channel(), 'authorId': 'UCaaaaaaaaaaaaaaaaaaaaaa'}, request);
    await expectLater(
        catalog.getArtist(_channelId), throwsA(isA<MusicCatalogException>()));
    expect(requests, hasLength(1));
  });

  test('opening a Music artist preserves the channel notification cursor',
      () async {
    final documents =
        await Directory.systemTemp.createTemp('videre-music-artist-test-');
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => documents.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(pathProvider, null);
      await documents.delete(recursive: true);
    });
    final account = await db.getCurrentlySelectedServer();
    final notificationStore = fileDb.forAccount(account);
    const channelUrl = '/channel/$_channelId';
    await notificationStore.upsertChannelNotification(
        ChannelNotification(channelUrl, 'Test artist', 'previous-video', 42));
    respond = (request) async => request.url.path.endsWith('/videos')
        ? _json({
            'videos': [_song()]
          }, request)
        : _json({
            ..._channel(),
            'latestVideos': [_song()]
          }, request);

    final api = Service(httpClient: client);
    catalog = InvidiousMusicCatalogService(api: api);
    expect((await catalog.getArtist(_channelId)).songs, hasLength(1));
    final cursor = await notificationStore.getChannelNotification(channelUrl);
    expect(cursor!.lastSeenVideoId, 'previous-video');
    expect(cursor.timestamp, 42);

    await api.getChannel(_channelId);
    expect(
        (await notificationStore.getChannelNotification(channelUrl))!
            .lastSeenVideoId,
        _songId);
  });

  test('a server switch discards search results from the previous account',
      () async {
    final pending = Completer<http.Response>();
    final started = Completer<http.Request>();
    respond = (request) {
      started.complete(request);
      return pending.future;
    };
    final search = catalog.searchSongs('song');
    final request = await started.future;
    const other = Server(url: 'https://other.example');
    await db.upsertServer(other);
    await db.useServer(other);
    pending.complete(_json([_song()], request));
    await expectLater(search, throwsA(isA<MusicCatalogException>()));
    expect(requests, hasLength(1));
  });

  test('a server switch stops playlist pagination', () async {
    respond = (request) async {
      const other = Server(url: 'https://other.example');
      await db.upsertServer(other);
      await db.useServer(other);
      return _json(_playlist(count: 100), request);
    };
    await expectLater(catalog.getPlaylist(_playlistId),
        throwsA(isA<MusicCatalogException>()));
    expect(requests, hasLength(1));
  });

  test('a backend preference change stops playlist pagination', () async {
    final selector = BackendSelector('backend', const [
      BackendOption('first', 'First'),
      BackendOption('second', 'Second'),
    ]);
    final account =
        selector.withSelection(await db.getCurrentlySelectedServer(), 'first');
    await db.upsertServer(account);
    respond = (request) async {
      expect(request.headers['Cookie'], 'backend=first');
      await db.upsertServer(selector.withSelection(account, 'second'));
      return _json(_playlist(count: 100), request);
    };
    await expectLater(catalog.getPlaylist(_playlistId),
        throwsA(isA<MusicCatalogException>()));
    expect(requests, hasLength(1));
  });

  test('a network route change stops playlist pagination', () async {
    respond = (request) async {
      await NetworkProxy.instance.initialize(
          saved: '{"enabled":true,"host":"127.0.0.1","port":19050}',
          configureNative: false);
      return _json(_playlist(count: 100), request);
    };
    await expectLater(catalog.getPlaylist(_playlistId),
        throwsA(isA<MusicCatalogException>()));
    expect(requests, hasLength(1));
  });

  group('saved playlist reopens', () {
    const bookmark = MusicLibraryEntry(
        kind: MusicLibraryKind.playlist,
        id: _playlistId,
        title: 'Saved playlist');

    Future<MusicCollection> openSaved({
      bool forceRefresh = false,
      bool Function()? isCurrent,
      void Function(MusicCollection)? onProgress,
    }) =>
        catalog.getSavedPlaylistProgressively(_playlistId,
            forceRefresh: forceRefresh,
            onProgress: onProgress ?? (_) {},
            isCurrent: isCurrent ?? () => true);

    Map<String, Object?> page(List<Object> songs, {int count = 1}) => {
          ..._playlist(songs: songs, count: count),
          'isListed': true,
        };

    setUp(
        () => MusicLibraryService.forProfile(db, db.profileId).save(bookmark));

    test(
        'verified public bookmarks reopen and refresh on the Music first choice',
        () async {
      await setMusicSource();
      respond = (request) async => _json(page([_song()]), request);
      // A legacy bookmark has no evidence that its ID can leave the current account.
      final current = await db.getCurrentlySelectedServer();
      expect((await openSaved()).catalogAccount?.accountId, current.accountId);
      final listed = await catalog.getPublicPlaylistProgressively(_playlistId,
          onProgress: (_) {}, isCurrent: () => true);
      await MusicLibraryService.forProfile(db, db.profileId)
          .save(MusicLibraryEntry.collection(listed, album: false));
      final reopened = await openSaved();
      expect(reopened.catalogAccount?.accountId, musicPrimary.accountId);
      final reopenedSource = reopened.tracks.single.toVideo().watchSource;
      expect(reopenedSource?.asBound(),
          WatchVideoAccount.fromServer(musicPrimary));
      expect(reopenedSource, isNot(reopenedSource?.asBound()));
      expect(await openSaved(), same(reopened));
      final refresh = await openSaved(forceRefresh: true);
      expect(refresh.catalogAccount?.accountId, musicPrimary.accountId);
      expect(requests.map((request) => request.url.origin),
          [current.url, musicPrimary.url, musicPrimary.url, musicPrimary.url]);
      respond = (request) async => _json({
            ...page([_song()]),
            'isListed': false
          }, request);
      await expectLater(openSaved(forceRefresh: true),
          throwsA(isA<MusicPlaylistAccessChanged>()));
      final library = MusicLibraryService.forProfile(db, db.profileId);
      final persisted =
          MusicLibraryEntry.tryParse(library.entries.single.toJson())!;
      expect(persisted.isListed, isFalse);
      expect(persisted.watchSource?.accountId, musicPrimary.accountId);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(
              primaryChoice:
                  InstanceActivityPreferences.choiceId(musicBackup)));
      requests.clear();
      // A stale public result, the persisted bookmark and the plain link may
      // only retry against the account that returned the private playlist.
      await expectLater(
          catalog.getPublicPlaylistProgressively(_playlistId,
              onProgress: (_) {}, isCurrent: () => true),
          throwsA(isA<MusicPlaylistAccessChanged>()));
      expect((await openSaved()).isListed, isFalse);
      expect((await catalog.getPlaylist(_playlistId)).catalogAccount?.accountId,
          musicPrimary.accountId);
      expect(requests.map((request) => request.url.origin),
          [musicPrimary.url, musicPrimary.url, musicPrimary.url]);

      // Restore the stored bookmark into a fresh database and catalog. No
      // in-process restriction or playlist cache carries into this reopen.
      final settings = db.getSettings(musicLibrarySettingName)!;
      await db.close();
      db = await SembastSqfDb.createInMemory();
      await db.upsertServer(current);
      await setMusicSource();
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(
              primaryChoice:
                  InstanceActivityPreferences.choiceId(musicBackup)));
      await db.saveSetting(settings);
      catalog = InvidiousMusicCatalogService(api: Service(httpClient: client));
      expect((await openSaved()).catalogAccount?.accountId,
          musicPrimary.accountId);
      expect(requests.last.url.origin, musicPrimary.url);
      await db.deleteServerById(musicPrimary);
      await expectLater(
          openSaved(), throwsA(isA<MusicPlaylistAccessChanged>()));
      expect(requests, hasLength(4));
    });

    for (final refreshing in [false, true]) {
      test(
          'mixed bookmark visibility preserves a ${refreshing ? "refresh" : "snapshot"} on the same account',
          () async {
        const publicId = 'PLpublic_bookmark';
        final library = MusicLibraryService.forProfile(db, db.profileId);
        await library.save(const MusicLibraryEntry(
            kind: MusicLibraryKind.playlist,
            id: publicId,
            title: 'Public playlist',
            isListed: true));
        final started = Completer<void>();
        final resume = Completer<void>();
        var holdRefresh = false;
        respond = (request) async {
          final id = request.url.pathSegments.last;
          if (id == publicId && holdRefresh) {
            started.complete();
            await resume.future;
          }
          return _json({
            ...page([_song()]),
            'playlistId': id
          }, request);
        };
        Future<MusicCollection> openPublic({bool refresh = false}) =>
            catalog.getSavedPlaylistProgressively(publicId,
                onProgress: (_) {},
                isCurrent: () => true,
                forceRefresh: refresh);

        final first = await openPublic();
        holdRefresh = refreshing;
        final pending = refreshing ? openPublic(refresh: true) : null;
        if (refreshing) await started.future;
        await openSaved();
        holdRefresh = false;
        resume.complete();
        final expected = await pending ?? first;
        expect(await openPublic(), same(expected));
        expect(requests.map((request) => request.url.pathSegments.last),
            [publicId, if (refreshing) publicId, _playlistId]);
      });
    }

    test('only matching private playlist metadata revokes a public route',
        () async {
      await setMusicSource();
      final library = MusicLibraryService.forProfile(db, db.profileId);
      Future<MusicCollection> openPublic() =>
          catalog.getPublicPlaylistProgressively(_playlistId,
              onProgress: (_) {}, isCurrent: () => true);
      respond = (request) async => _json({
            ...page([_song()]),
            'playlistId': 'PLother',
            'isListed': false
          }, request);
      await expectLater(openPublic(), throwsA(isA<MusicCatalogException>()));
      expect(library.restrictedPlaylistSource(_playlistId), isNull);
      respond = (request) async => http.Response('{"error":"Forbidden"}', 403,
          headers: {'content-type': 'application/json'}, request: request);
      await expectLater(openPublic(), throwsA(isA<InvidiousServiceError>()));
      expect(library.restrictedPlaylistSource(_playlistId), isNull);

      respond = (request) async => _json({
            ...page([_song(index: 1)], count: 2),
            if (request.url.queryParameters['page'] == '2') 'isListed': false,
          }, request);
      await expectLater(
          openPublic(), throwsA(isA<MusicPlaylistAccessChanged>()));
      expect(library.restrictedPlaylistSource(_playlistId)?.accountId,
          musicPrimary.accountId);
    });

    test('a terminal empty page keeps a cold saved playlist playable',
        () async {
      respond = (request) async => _json(
          page(request.url.queryParameters['page'] == '1' ? [_song()] : [],
              count: 3),
          request);
      final cold = await openSaved();
      expect(cold.loadingComplete, isTrue);
      expect(cold.tracks.map((track) => track.videoId), [_songId]);
      expect((await openSaved()).tracks, hasLength(1));
      expect(requests.map((request) => request.url.queryParameters['page']),
          ['1', '2', '1', '2']);

      respond = (request) async => _json(
          page([
            {..._song(), 'title': 'Full result'}
          ]),
          request);
      expect((await openSaved()).tracks.single.title, 'Full result');
      expect((await openSaved()).tracks.single.title, 'Full result');
      expect(requests.map((request) => request.url.queryParameters['page']),
          ['1', '2', '1', '2', '1']);
    });

    test('a truncated refresh cannot replace the complete saved snapshot',
        () async {
      respond = (request) async =>
          _json(page([_song(), _song(index: 1)], count: 2), request);
      final cached = await openSaved();
      expect(cached.tracks, hasLength(2));

      respond = (request) async => _json(
          page(request.url.queryParameters['page'] == '1' ? [_song()] : [],
              count: 2),
          request);
      await expectLater(
          openSaved(forceRefresh: true), throwsA(isA<MusicCatalogException>()));
      expect(await openSaved(), same(cached));
      expect(requests.map((request) => request.url.queryParameters['page']),
          ['1', '1', '2']);
    });

    test('concurrent reopens share pending pages with independent callers',
        () async {
      final started = Completer<http.Request>();
      final pending = Completer<http.Response>();
      respond = (request) {
        if (request.url.queryParameters['page'] == '1') {
          if (!started.isCompleted) started.complete(request);
          return pending.future;
        }
        return Future.value(_json(page([_song(index: 1)], count: 2), request));
      };

      var firstCurrent = true;
      final first = openSaved(isCurrent: () => firstCurrent);
      final firstCancelled =
          expectLater(first, throwsA(isA<MusicCatalogException>()));
      final request = await started.future;
      final second = openSaved();
      await Future<void>.delayed(Duration.zero);
      firstCurrent = false;
      pending.complete(_json(page([_song()], count: 2), request));

      final result = await second;
      await firstCancelled;
      expect(result.tracks.map((track) => track.playlistIndex), [0, 1]);
      expect(requests.map((request) => request.url.queryParameters['page']),
          ['1', '2']);
    });

    test('a refresh finishes for display after a playlist is unbookmarked',
        () async {
      final library = MusicLibraryService.forProfile(db, db.profileId);
      respond = (request) async => _json(page([_song()]), request);
      await openSaved();

      final started = Completer<http.Request>();
      final pending = Completer<http.Response>();
      respond = (request) {
        started.complete(request);
        return pending.future;
      };
      final refreshing = openSaved(forceRefresh: true);
      final request = await started.future;
      await library.remove(bookmark.kind, bookmark.id);
      pending.complete(_json(
          page([
            {..._song(), 'title': 'Refresh finished'}
          ]),
          request));
      expect((await refreshing).tracks.single.title, 'Refresh finished');

      await library.save(bookmark);
      respond = (request) async => _json(
          page([
            {..._song(), 'title': 'New save'}
          ]),
          request);
      expect((await openSaved()).tracks.single.title, 'New save');
      expect(requests, hasLength(3));
    });

    test('removing and saving again invalidates cached and pending tracks',
        () async {
      final library = MusicLibraryService.forProfile(db, db.profileId);
      respond = (request) async => _json(
          page([
            {..._song(), 'title': 'Old save'}
          ]),
          request);
      expect((await openSaved()).tracks.single.title, 'Old save');

      final started = Completer<http.Request>();
      final pending = Completer<http.Response>();
      respond = (request) {
        started.complete(request);
        return pending.future;
      };
      final previous = openSaved(forceRefresh: true);
      final obsolete =
          expectLater(previous, throwsA(isA<MusicCatalogException>()));
      final request = await started.future;
      await library.remove(bookmark.kind, bookmark.id);
      await library.save(bookmark);

      respond = (request) async => _json(
          page([
            {..._song(), 'title': 'New save'}
          ]),
          request);
      expect((await openSaved()).tracks.single.title, 'New save');
      pending.complete(_json(
          page([
            {..._song(), 'title': 'Late old save'}
          ]),
          request));
      await obsolete;
      expect((await openSaved()).tracks.single.title, 'New save');
      expect(requests, hasLength(3));
    });

    test('loss of public access invalidates a completed saved snapshot',
        () async {
      respond = (request) async => _json(
          page([
            {..._song(), 'title': 'Before access changed'}
          ]),
          request);
      expect((await openSaved()).tracks.single.title, 'Before access changed');

      respond = (request) async => _json({
            ...page([
              {..._song(), 'title': 'Unlisted result'}
            ]),
            'isListed': false,
          }, request);
      await expectLater(openSaved(forceRefresh: true),
          throwsA(isA<MusicPlaylistAccessChanged>()));

      respond = (request) async => _json(
          page([
            {..._song(), 'title': 'Public again'}
          ]),
          request);
      final progress = <MusicCollection>[];
      expect((await openSaved(onProgress: progress.add)).tracks.single.title,
          'Public again');
      expect(progress, isEmpty);
      expect(requests, hasLength(3));
    });

    group('NerdVPN access', () {
      const sessions = MethodChannel('videre/gateway_sessions');
      late int keyRevision;
      int? keyIntent;
      String? accessError;

      setUp(() async {
        const account = Server(
            url: 'https://invidious.nerdvpn.de', id: 'saved-playlist-account');
        await db.upsertServer(account);
        await db.useServer(account);
        keyRevision = 1;
        keyIntent = 1;
        accessError = null;
        final platform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(sessions, (call) async {
          expect(call.method, 'resolve');
          return {
            'enabled': false,
            'needsSignIn': false,
            'apiKeyRevision': keyRevision,
            'apiKeyIntent': keyIntent,
            'accessError': accessError,
          };
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(sessions, null);
          debugDefaultTargetPlatformOverride = platform;
        });
      });

      test('same-intent key rotation keeps the playlist request current',
          () async {
        respond = (request) async {
          keyRevision++;
          return _json(page([_song()]), request);
        };
        final cached = await openSaved();
        expect(await openSaved(), same(cached));
        expect(requests, hasLength(1));

        respond = (request) async {
          keyRevision++;
          keyIntent = keyIntent! + 1;
          return _json(page([_song()]), request);
        };
        await expectLater(openSaved(forceRefresh: true),
            throwsA(isA<MusicPlaylistAccessChanged>()));
      });

      test('temporary access failures preserve the verified snapshot',
          () async {
        respond = (request) async => _json(page([_song()]), request);
        final cached = await openSaved();

        for (final (code, error) in [
          (429, 'rate_limited'),
          (503, 'unavailable')
        ]) {
          respond = (request) async {
            keyRevision++;
            accessError = code == 429 ? 'rateLimited' : 'unavailable';
            return http.Response(jsonEncode({'error': error}), code,
                request: request,
                headers: {'content-type': 'application/json'});
          };
          await expectLater(openSaved(forceRefresh: true),
              throwsA(isA<InvidiousServiceError>()));
          expect(await openSaved(), same(cached));
        }

        for (final state in ['rateLimited', 'unavailable']) {
          respond = (_) async => throw NerdVpnAccessRequired(state);
          await expectLater(openSaved(forceRefresh: true),
              throwsA(isA<NerdVpnAccessRequired>()));
          expect(await openSaved(), same(cached));
        }

        keyIntent = null;
        accessError = 'rateLimited';
        await expectLater(openSaved(), throwsA(isA<NerdVpnAccessRequired>()));
        keyIntent = 1;
        expect(await openSaved(), same(cached));

        accessError = 'signInRequired';
        await expectLater(
            openSaved(), throwsA(isA<MusicPlaylistAccessChanged>()));
        accessError = null;
        respond = (request) async => _json(page([_song()]), request);
        expect(await openSaved(), isNot(same(cached)));
        expect(requests, hasLength(6));
      });
    });

    test('saved playlist with unspecified visibility is read on every reopen',
        () async {
      respond = (request) async => _json(_playlist(count: 1), request);

      expect((await openSaved()).tracks, hasLength(1));
      expect((await openSaved()).tracks, hasLength(1));
      expect(requests, hasLength(2));
    });

    test('a bookmarked playlist of unknown visibility keeps its source account',
        () async {
      await setMusicSource();
      await db.useServer(musicBackup);
      respond = (request) async => _json(_playlist(count: 1), request);
      final opened = await catalog.getPlaylist(_playlistId);
      expect(opened.isListed, isNull);
      final library = MusicLibraryService.forProfile(db, db.profileId);
      await library.save(MusicLibraryEntry.collection(opened, album: false));

      await db.useServer(musicPrimary);
      final reopened = await openSaved();
      expect(reopened.catalogAccount?.accountId, musicBackup.accountId);
      expect(requests.map((request) => request.url.origin),
          [musicBackup.url, musicBackup.url]);

      await db.deleteServerById(musicBackup);
      await expectLater(
          openSaved(), throwsA(isA<MusicPlaylistAccessChanged>()));
      expect(requests, hasLength(2));
    });

    test('a filtered saved playlist is read on every reopen', () async {
      respond = (request) async => _json(
          page(
              request.url.queryParameters['page'] == '1'
                  ? [
                      _song(),
                      {..._song(index: 1), 'title': '[Private video]'}
                    ]
                  : [],
              count: 2),
          request);

      expect((await openSaved()).tracks, hasLength(1));
      expect((await openSaved()).tracks, hasLength(1));
      expect(requests.map((request) => request.url.queryParameters['page']),
          ['1', '2', '1', '2']);
    });

    for (final change in ['profile', 'account', 'server', 'headers', 'proxy']) {
      test('leaving the $change scope makes pending and cached tracks obsolete',
          () async {
        final selected = (await db.getCurrentlySelectedServer())
            .copyWith(id: 'original-playlist-account', inUse: true);
        await db.upsertServer(selected);
        await db.useServer(selected);
        respond = (request) async => _json(
            page([
              {..._song(), 'title': 'Previous scope'}
            ]),
            request);
        expect((await openSaved()).tracks.single.title, 'Previous scope');

        final started = Completer<http.Request>();
        final pending = Completer<http.Response>();
        respond = (request) {
          started.complete(request);
          return pending.future;
        };
        final previous = openSaved(forceRefresh: true);
        final obsolete =
            expectLater(previous, throwsA(isA<MusicCatalogException>()));
        final request = await started.future;
        switch (change) {
          case 'profile':
            final other = await db.createProfile('Other listener');
            await db.useProfile(other.id);
            await db.upsertServer(selected.copyWith(profileId: other.id));
            await MusicLibraryService.forProfile(db, other.id).save(bookmark);
          case 'account':
            final other = selected.copyWith(id: 'other-playlist-account');
            await db.upsertServer(other);
            await db.useServer(other);
          case 'server':
            await db.upsertServer(
                selected.copyWith(url: 'https://different.example'));
          case 'headers':
            await db.upsertServer(
                selected.copyWith(customHeaders: {'X-Test': 'different'}));
          case 'proxy':
            await NetworkProxy.instance.initialize(
                saved: '{"enabled":true,"host":"127.0.0.1","port":19050}',
                configureNative: false);
        }
        respond = (request) async => _json(
            page([
              {..._song(), 'title': 'Current scope'}
            ]),
            request);
        expect((await openSaved()).tracks.single.title, 'Current scope');

        pending.complete(_json(
            page([
              {..._song(), 'title': 'Late old scope'}
            ]),
            request));
        await obsolete;
        expect((await openSaved()).tracks.single.title, 'Current scope');
        expect(requests, hasLength(3));
      });
    }
  });

  test('Music keeps a playlist track with a damaged thumbnail variant',
      () async {
    respond = (request) async => _json(
        _playlist(count: 1, songs: [
          {
            ..._song(),
            'videoThumbnails': [
              {'url': 'https:///missing/host.jpg', 'width': 640, 'height': 360},
              {'url': '/vi/incomplete.jpg', 'width': 480},
              {
                'url': '/vi/$_songId/mqdefault.jpg',
                'width': 320,
                'height': 180
              },
            ],
          }
        ]),
        request);
    final collection = await catalog.getPlaylist(_playlistId);
    expect(collection.tracks.single.videoId, _songId);
    expect(collection.thumbnails.single.url, '/vi/$_songId/mqdefault.jpg');
  });

  test(
      'music playlist preview uses the first usable poster across loaded pages',
      () async {
    final visible = _discoveryId(2);
    respond = (request) async {
      final first = request.url.queryParameters['page'] == '1';
      return _json(
          _playlist(count: 4, songs: [
            if (first)
              {..._song(), 'videoThumbnails': []}
            else ...[
              {..._song(id: _discoveryId(1), index: 1), 'isListed': false},
              _song(id: visible, index: 2),
              _song(id: _discoveryId(3), index: 3),
            ],
          ]),
          request);
    };
    final collection = await catalog.getPlaylist(_playlistId);
    expect(collection.thumbnails.single.url, '/vi/$visible/mqdefault.jpg');
    expect(collection.tracks, hasLength(4));
    expect(requests.map((request) => request.url.queryParameters['page']),
        ['1', '2']);
  });

  test('terminal empty page completes playlists with unavailable entries',
      () async {
    respond = (request) async => _json(
        _playlist(
            songs: request.url.queryParameters['page'] == '1' ? [_song()] : [],
            count: 3),
        request);
    final collection = await catalog.getPlaylist(_playlistId);
    expect(collection.tracks.map((track) => track.videoId), [_songId]);
    expect(requests, hasLength(2));
  });

  test('official charts use only selected-instance playlist pages', () async {
    final chartId = musicCharts.first.playlistId;
    final previousService = service;
    final enrichmentRequests = <Uri>[];
    final enrichmentClient = MockClient((request) async {
      enrichmentRequests.add(request.url);
      return _json({'titles': [], 'thumbnails': []}, request);
    });
    service = Service(httpClient: enrichmentClient);
    addTearDown(() {
      service = previousService;
      enrichmentClient.close();
    });
    await db.saveSetting(SettingsValue(dearrowSettingName, 'true'));
    await db.saveSetting(SettingsValue(dearrowThumbnailsSettingName, 'true'));

    respond = (request) async {
      expect(request.url.origin, 'https://invidious.example');
      expect(request.url.path, '/api/v1/playlists/$chartId');
      final songs = switch (request.url.queryParameters['page']) {
        '1' => [
            {..._song(index: 0), 'title': 'First chart song'},
            {..._song(index: 1), 'title': '[Private video]'},
          ],
        '2' => [
            {..._song(index: 2), 'title': 'Last chart song'},
          ],
        _ => <Object>[],
      };
      return _json({
        ..._playlist(songs: songs, count: 3),
        'playlistId': chartId,
      }, request);
    };

    final chart = await catalog.getPlaylist(chartId);
    expect(chart.tracks.map((track) => track.title),
        ['First chart song', 'Last chart song']);
    expect(requests.map((request) => request.url.queryParameters['page']),
        ['1', '2', '3']);
    expect(enrichmentRequests, isEmpty);
  });

  test(
      'Music resume follows the bookmarked occurrence after an earlier duplicate is deleted',
      () async {
    const other = 'othermusic1';
    final sequence = [_songId, other, _songId, _discoveryId(3)];
    var firstIndex = 0;
    respond = (request) async => _json(
        _playlist(count: sequence.length - firstIndex, songs: [
          for (var i = firstIndex; i < sequence.length; i++)
            {
              ..._song(id: sequence[i], index: i - firstIndex),
              'indexId': 'entry-$i'
            }
        ]),
        request);
    Future<List<Video>> load() async {
      final collection = await catalog.getPlaylist(_playlistId);
      return assignPlaylistEntryIds(
          collection.tracks.map((track) => track.toVideo()));
    }

    final before = await load();
    final reference = PlaylistReference(
        kind: PlaylistSourceKind.public,
        profileId: db.profileId,
        playlistId: _playlistId);
    final progress = PlaylistProgressService.forProfile(db, db.profileId);
    await progress.save(reference, before[2], entries: before);
    firstIndex = 1;
    final after = await load();
    final target = progress.get(reference)!.resolve(after)!;
    expect(target.video.indexId, 'entry-2');
    expect(target.index, 1);
    expect(target.missing, isFalse);
  });

  test('overlapping Invidious pages preserve every playlist occurrence',
      () async {
    respond = (request) async {
      final page = int.parse(request.url.queryParameters['page']!);
      final start = switch (page) { 1 => 0, 2 => 50, _ => 150 };
      final end = switch (page) { 1 => 200, 2 => 250, _ => 300 };
      return _json(
          _playlist(count: 300, songs: [
            for (var index = start; index < end; index++)
              {
                ..._song(index: index),
                'indexId': 'occurrence-$index',
                'title': 'Occurrence $index',
              },
          ]),
          request);
    };
    final partial = <MusicCollection>[];
    final collection = await catalog.getPlaylistProgressively(_playlistId,
        onProgress: partial.add, isCurrent: () => true);
    expect(partial.map((page) => page.tracks.length), [200, 250]);
    expect(partial.every((page) => !page.loadingComplete), isTrue);
    expect(collection.loadingComplete, isTrue);
    expect(collection.tracks.map((track) => track.title),
        [for (var index = 0; index < 300; index++) 'Occurrence $index']);
    expect(
        collection.tracks.every((track) => track.videoId == _songId), isTrue);
    expect(collection.tracks.map((track) => track.toVideo().index),
        List.generate(300, (index) => index));
    expect(collection.tracks.map((track) => track.toVideo().indexId),
        List.generate(300, (index) => 'occurrence-$index'));
    expect(requests, hasLength(3));
  });

  test('closing a progressive playlist stops further requests', () async {
    respond = (request) async =>
        _json(_playlist(songs: [_song(index: 0)], count: 3), request);
    var current = true;
    await expectLater(
        catalog.getPlaylistProgressively(_playlistId,
            onProgress: (_) {
              current = false;
            },
            isCurrent: () => current),
        throwsA(isA<MusicCatalogException>()));
    expect(requests, hasLength(1));
  });

  test('filtered overlap does not prematurely finish a playlist', () async {
    respond = (request) async {
      final page = int.parse(request.url.queryParameters['page']!);
      final indices = switch (page) {
        1 => [0, 1, 2, 3, 4],
        2 => [1, 2, 3, 4, 5],
        3 => [6],
        _ => <int>[],
      };
      return _json(
          _playlist(count: 7, songs: [
            for (final index in indices)
              {
                ..._song(index: index),
                'title': index == 1 || index == 3
                    ? '[Private video]'
                    : 'Occurrence $index',
              },
          ]),
          request);
    };
    final collection = await catalog.getPlaylist(_playlistId);
    expect(collection.tracks.map((track) => track.title), [
      'Occurrence 0',
      'Occurrence 2',
      'Occurrence 4',
      'Occurrence 5',
      'Occurrence 6',
    ]);
    expect(requests, hasLength(4));
  });

  for (final omittedByServer in [false, true]) {
    test('unavailable entries allow final lookback (omitted=$omittedByServer)',
        () async {
      respond = (request) async {
        final page = int.parse(request.url.queryParameters['page']!);
        final start =
            switch (page) { 1 => 0, 2 => 50, 3 => 150, 4 => 250, _ => 300 };
        final end = switch (page) { 1 => 200, 2 => 250, _ => 300 };
        return _json(
            _playlist(count: 300, songs: [
              for (var index = start; index < end; index++)
                if (!omittedByServer || index != 10)
                  {
                    ..._song(index: index),
                    'title':
                        index == 10 ? '[Private video]' : 'Occurrence $index',
                  },
            ]),
            request);
      };
      final collection = await catalog.getPlaylist(_playlistId);
      expect(collection.tracks.map((track) => track.title), [
        for (var index = 0; index < 300; index++)
          if (index != 10) 'Occurrence $index',
      ]);
      expect(requests, hasLength(5));
    });
  }

  for (final id in [_playlistId, _albumId]) {
    test('public collection $id previews a fresh snapshot and always reloads',
        () async {
      final started = Completer<void>();
      final responseGate = Completer<void>();
      var request = 0;
      respond = (message) async {
        expect(message.url.path, '/api/v1/playlists/$id');
        final current = ++request;
        if (current == 2) {
          started.complete();
          await responseGate.future;
        }
        return http.Response(
            jsonEncode({
              ..._playlist(count: 1, songs: [
                {..._song(), 'title': 'Song $current'},
              ]),
              'playlistId': id,
              'isListed': true,
              'title': 'Collection $current',
            }),
            200,
            request: message,
            headers: {
              'content-type': 'application/json',
              'cache-control': current == 2 ? 'no-store' : 'public, max-age=20',
            });
      };
      final previews = <MusicCollection>[];
      final previewShown = Completer<void>();
      Future<MusicCollection> open() => catalog.getPublicPlaylistWithPreview(id,
          isCurrent: () => true,
          onProgress: (_) {},
          onPreview: (collection, validFor) {
            expect(validFor, greaterThan(Duration.zero));
            expect(validFor, lessThanOrEqualTo(const Duration(seconds: 20)));
            previews.add(collection);
            if (!previewShown.isCompleted) previewShown.complete();
          });

      expect((await open()).title, 'Collection 1');
      expect(previews, isEmpty);
      final refreshing = open();
      try {
        await started.future.timeout(const Duration(seconds: 5));
        await previewShown.future.timeout(const Duration(seconds: 5));
        final cached = previews.single;
        expect(cached.title, 'Collection 1');
        expect(cached.tracks.single.title, 'Song 1');
        expect(cached.tracks.single.watchSource, isNull);
        expect(cached.tracks.single.playbackVideo, isNull);
      } finally {
        responseGate.complete();
      }
      expect((await refreshing).title, 'Collection 2');
      expect((await open()).title, 'Collection 3');
      expect(previews, hasLength(1));
      expect(requests, hasLength(3));
    });
  }

  test('exact artist overview can preview while the channel reloads', () async {
    final started = Completer<void>();
    final responseGate = Completer<void>();
    var request = 0;
    respond = (message) async {
      expect(message.url.path, '/api/v1/channels/$_channelId');
      final current = ++request;
      if (current == 2) {
        started.complete();
        await responseGate.future;
      }
      return http.Response(
          jsonEncode({..._channel(), 'author': 'Artist $current'}), 200,
          request: message,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'public, max-age=20',
          });
    };
    final previews = <MusicArtistPage>[];
    final previewShown = Completer<void>();
    Future<MusicArtistPage> open() =>
        catalog.getArtistOverviewWithPreview(_channelId,
            isCurrent: () => true,
            onPreview: (page, _) {
              previews.add(page);
              if (!previewShown.isCompleted) previewShown.complete();
            });
    expect((await open()).artist.name, 'Artist 1');
    expect(previews, isEmpty);
    final refreshing = open();
    try {
      await started.future.timeout(const Duration(seconds: 5));
      await previewShown.future.timeout(const Duration(seconds: 5));
      expect(previews.single.artist.name, 'Artist 1');
      expect(previews.single.songs, isEmpty);
      expect(previews.single.topicRecentUploads, isNull);
    } finally {
      responseGate.complete();
    }
    expect((await refreshing).artist.name, 'Artist 2');
    expect(requests, hasLength(2));
  });

  test('repeated playlist pages do not manufacture a complete collection',
      () async {
    respond = (request) async => _json(_playlist(count: 2), request);
    await expectLater(catalog.getPlaylist(_playlistId),
        throwsA(isA<MusicCatalogException>()));
    expect(requests, hasLength(2));
  });

  test('reordered pages with no new occurrences cannot loop', () async {
    respond = (request) async => _json(
        _playlist(count: 3, songs: [
          for (final index
              in request.url.queryParameters['page'] == '1' ? [0, 1] : [1, 0])
            _song(index: index),
        ]),
        request);
    await expectLater(catalog.getPlaylist(_playlistId),
        throwsA(isA<MusicCatalogException>()));
    expect(requests, hasLength(3));
  });

  test('playlist metadata changes do not mix different collections', () async {
    respond = (request) async => _json(
        _playlist(count: request.url.queryParameters['page'] == '1' ? 3 : 4),
        request);
    await expectLater(catalog.getPlaylist(_playlistId),
        throwsA(isA<MusicCatalogException>()));
    expect(requests, hasLength(2));
  });

  test('playlist loading has a finite page budget', () async {
    respond = (request) async => _json(
        _playlist(songs: [
          _song(index: int.parse(request.url.queryParameters['page']!))
        ], count: 51),
        request);
    await expectLater(catalog.getPlaylist(_playlistId),
        throwsA(isA<MusicCatalogException>()));
    expect(requests, hasLength(50));
  });

  test('blank queries and invalid identifiers do not request data', () async {
    expect(await catalog.searchSongs('  '), isEmpty);
    expect(await catalog.searchArtists(''), isEmpty);
    expect(await catalog.searchPlaylists('\n'), isEmpty);
    expect(() => catalog.getSong('../video'),
        throwsA(isA<MusicCatalogException>()));
    expect(() => catalog.getArtist('../channel'),
        throwsA(isA<MusicCatalogException>()));
    expect(() => catalog.getPlaylist('../playlist'),
        throwsA(isA<MusicCatalogException>()));
    expect(requests, isEmpty);
  });
}
