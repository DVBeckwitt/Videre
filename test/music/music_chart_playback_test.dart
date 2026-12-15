import 'dart:convert';
import 'dart:io';

import 'package:clipious/globals.dart' as globals;
import 'package:clipious/music/models/ranked_music_chart.dart';
import 'package:clipious/music/services/invidious_music_catalog_service.dart';
import 'package:clipious/music/services/music_chart_playback.dart';
import 'package:clipious/network/direct_http_client.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter_test/flutter_test.dart';

const _removed = 'leftthelist';
const _badMedia = 'invalidbody';
const _playable = 'workingcopy';
const _live = 'livedistrac';
const _title = 'Reference recording';
const _artist = 'Reference artist';
const _album = 'Debut album';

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
  missingFormat,
  oversized,
  unauthorized,
  rateLimited,
  cover
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (scenario, description) in [
    (
      _ChartCase.playableCopy,
      'chart route admits AAC after removed details and an HTML media reply'
    ),
    (
      _ChartCase.missingFormat,
      'chart plays the same artist live edition after missing formats'
    ),
    (
      _ChartCase.oversized,
      'chart ranks a large set of same-title uploads before verifying eight'
    ),
    (_ChartCase.unauthorized, 'chart stops after authorization fails on media'),
    (_ChartCase.rateLimited, 'chart stops after a media cooldown'),
    (
      _ChartCase.cover,
      'chart plays only a cover naming the requested artist after missing formats'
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
      final rows = switch (scenario) {
        _ChartCase.playableCopy =>
          [_removed, _badMedia, _live, _playable].map(_row).toList(),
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
          } else if (id == _badMedia) {
            response.headers.contentType = ContentType.html;
            response.write('<html>Expected a playable audio response</html>');
          } else if (id == _playable || id == _live) {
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
          if (path == '/api/v1/search') {
            response.write(jsonEncode(rows));
          } else if (path.startsWith('/api/v1/videos/') && id == _removed) {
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
              'genre': 'Music',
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

      final chosen = await HttpOverrides.runZoned(() async {
        final api = globals.service = Service(wait: (_) async {});
        return resolveRankedMusicChartEntry(
            const MusicChartEntry(
                title: _title,
                artist: _artist,
                album: _album,
                durationSeconds: 212,
                rank: 1),
            database: database,
            profileId: database.profileId,
            catalog: InvidiousMusicCatalogService(api: api),
            isCurrent: () => true);
      }, createHttpClient: (_) => createDirectHttpClient());
      final searches = requests.where((path) => path == '/api/v1/search');
      final details =
          requests.where((path) => path.startsWith('/api/v1/videos/')).toSet();
      switch (scenario) {
        case _ChartCase.playableCopy:
          expect(chosen?.videoId, _playable);
          expect(details, contains('/api/v1/videos/$_removed'));
          expect(details, isNot(contains('/api/v1/videos/$_live')));
          expect(searches, hasLength(1));
          expect(byteRanges,
              {_badMedia: 'bytes=0-65535', _playable: 'bytes=0-65535'});
        case _ChartCase.missingFormat:
          expect(chosen?.videoId, _live);
          expect(chosen?.musicMetadata?.title, '$_title (Live)');
          expect(byteRanges.keys, [_live]);
        case _ChartCase.oversized:
          expect(chosen?.videoId, _playable);
          expect(searches, hasLength(1));
          expect(details.length, lessThanOrEqualTo(8));
          expect(byteRanges.keys, [_playable]);
        case _ChartCase.unauthorized:
        case _ChartCase.rateLimited:
          expect(chosen, isNull);
          expect(searches, hasLength(1));
          expect(details, isNot(contains('/api/v1/videos/$_live')));
          expect(byteRanges.keys, [_badMedia]);
        case _ChartCase.cover:
          expect(chosen?.videoId, _playable);
          expect(chosen?.musicMetadata?.title, '$_artist - $_title (Cover)');
          expect(byteRanges.keys, [_playable]);
      }
    });
  }
}
