import 'dart:convert';
import 'dart:io';

import 'package:clipious/globals.dart' show db, service;
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/services/backup_playback_probe.dart';
import 'package:clipious/settings/services/media_companion_probe.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/media_companion_transport.dart';

const _primary = Server(id: 'a', url: 'https://a.example');
const _first = Server(id: 'b', url: 'https://b.example');
const _second = Server(id: 'c', url: 'https://c.example');

Future<void> _save(List<String> choices,
        {InstanceActivity activity = InstanceActivity.music}) =>
    InstanceActivityPreferences.save(
        db, activity, InstanceActivityPreference(backups: choices));

http.Response _details(http.Request request, {bool listed = true}) =>
    http.Response(
        jsonEncode({
          'videoId': setupSampleVideoId,
          'isListed': listed,
          'title': 'Sample',
          'adaptiveFormats': [
            {
              'url': '${request.url.origin}/videoplayback',
              'type': 'audio/mp4',
              'itag': '140',
              'bitrate': '128000',
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json'});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.github.dvbeckwitt.videre/music_opening');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final sample =
      File('test/fixtures/music_playability/tone.m4a').readAsBytesSync();
  final metadata = <http.Request>[];
  final media = <http.Request>[];
  final decodes = <Uint8List>[];
  late DateTime now;
  late Service previous;
  late Future<http.Response> Function(http.Request) details;
  late Future<http.Response> Function(http.Request) audio;

  setUp(() async {
    now = DateTime.utc(2026);
    previous = service;
    metadata.clear();
    media.clear();
    decodes.clear();
    db = await SembastSqfDb.createInMemory();
    for (final account in [_primary, _first, _second]) {
      await db.upsertServer(account);
    }
    await db.useServer(_primary);
    details = (request) async => _details(request);
    audio = (request) async => http.Response.bytes(sample, 206, headers: {
          'content-type': 'audio/mp4',
          'content-range': 'bytes 0-${sample.length - 1}/${sample.length}',
        });
    service = Service(
        now: () => now,
        httpClient: MockClient((request) {
          metadata.add(request);
          return details(request);
        }));
    messenger.setMockMethodCallHandler(channel, (call) async {
      decodes.add(call.arguments as Uint8List);
      return call.method == 'decode';
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    service.httpClient.close();
    service = previous;
    await db.close();
  });

  Future<List<(String, BackupProbeOutcome)>> run(
      [InstanceActivity activity = InstanceActivity.music]) async {
    final results = <(String, BackupProbeOutcome)>[];
    await testPlaybackBackups(activity,
        cancellation: HttpRequestCancellation(),
        isCurrent: () => true,
        onProgress: (server, result) {
          if (result != null) results.add((server.accountId, result.outcome));
        },
        openClient: () => MockClient((request) {
              media.add(request);
              return audio(request);
            }));
    return results;
  }

  test(
      'ranked backups test distinct saved origins, using only a bounded public sample',
      () async {
    await db
        .upsertServer(const Server(id: 'z', url: 'https://b.example/alias'));
    await _save([InstanceActivityPreferences.rankedSaved]);
    expect(await run(), [
      ('b', BackupProbeOutcome.decoded),
      ('c', BackupProbeOutcome.decoded),
    ]);
    expect(metadata.map((request) => request.url.host),
        ['b.example', 'c.example']);
    for (final request in metadata) {
      expect(request.url.pathSegments.last, setupSampleVideoId);
      expect(request.url.queryParameters['local'], 'true');
    }
    expect(
        media.map((request) => request.url.host), ['b.example', 'c.example']);
    for (final request in media) {
      expect(request.headers['range'], 'bytes=0-262143');
      expect(request.followRedirects, isFalse);
    }
    expect(decodes, [sample, sample]);
    expect((await db.getCurrentlySelectedServer()).accountId, 'a');
  });

  test(
      'Best saved checks one backup for Video, decode failure stays inconclusive',
      () async {
    await _save([InstanceActivityPreferences.bestSaved],
        activity: InstanceActivity.video);
    messenger.setMockMethodCallHandler(channel, (call) async => false);
    expect(await run(InstanceActivity.video),
        [('b', BackupProbeOutcome.inconclusive)]);
    expect(metadata, hasLength(1));
    expect(media, hasLength(1));
  });

  test('media retry-after is respected without stopping a different backup',
      () async {
    await _save(['b', 'c']);
    audio = (request) async => http.Response('', 403,
        headers: request.url.host == 'b.example' ? {'retry-after': '120'} : {});
    expect(await run(), [
      ('b', BackupProbeOutcome.audioFailed),
      ('c', BackupProbeOutcome.audioFailed),
    ]);
    expect(await run(), [
      ('b', BackupProbeOutcome.cooldown),
      ('c', BackupProbeOutcome.audioFailed),
    ]);
    expect(metadata.map((request) => request.url.host),
        ['b.example', 'c.example', 'c.example']);
    expect(media, hasLength(3));
    expect(decodes, isEmpty);
  });

  for (final (header, seconds) in [
    (null, 30),
    ('malformed', 30),
    ('0', 0),
    ('65', 65),
  ]) {
    test(
        'same-origin audio 429 with Retry-After $header waits $seconds seconds',
        () async {
      await _save(['b']);
      audio = (request) async => http.Response('', 429, headers: {
            if (header != null) 'retry-after': header,
          });
      expect(await run(), [('b', BackupProbeOutcome.audioFailed)]);
      if (seconds > 0) {
        now = now.add(Duration(seconds: seconds - 1));
        expect(await run(), [('b', BackupProbeOutcome.cooldown)]);
        expect(metadata, hasLength(1));
        expect(media, hasLength(1));
        now = now.add(const Duration(seconds: 1));
      }
      expect(await run(), [('b', BackupProbeOutcome.audioFailed)]);
      expect(metadata, hasLength(2));
      expect(media, hasLength(2));
      expect(decodes, isEmpty);
    });
  }

  test('a media companion 429 does not cool down its parent instance',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    mockMediaCompanionTransport();
    await db.setMediaCompanionOrigin(_first, 'https://edge.example',
        enabled: true);
    await _save(['b']);
    audio = (request) async => request.url.host == 'b.example'
        ? http.Response('', 302,
            headers: {'location': 'https://edge.example/videoplayback'})
        : http.Response('', 429);
    for (var i = 0; i < 2; i++) {
      expect(await run(), [('b', BackupProbeOutcome.audioFailed)]);
    }
    expect(media.map((request) => request.url.host),
        ['b.example', 'edge.example', 'b.example', 'edge.example']);
  });

  test('unlisted sample and disallowed media redirect cannot trigger a decode',
      () async {
    await _save(['b', 'c']);
    details = (request) async =>
        _details(request, listed: request.url.host != 'b.example');
    audio = (request) async => http.Response('', 302,
        headers: {'location': 'https://unapproved.example/videoplayback'});
    expect(await run(), [
      ('b', BackupProbeOutcome.metadataFailed),
      ('c', BackupProbeOutcome.inconclusive),
    ]);
    expect(media.single.url.host, 'c.example');
    expect(decodes, isEmpty);
  });

  test('metadata Retry-After blocks a new test on that account only', () async {
    await _save(['b', 'c']);
    details = (request) async => request.url.host == 'b.example'
        ? http.Response('{"error":"busy"}', 429, headers: {
            'content-type': 'application/json',
            'retry-after': '120',
          })
        : _details(request);
    expect(await run(), [
      ('b', BackupProbeOutcome.metadataFailed),
      ('c', BackupProbeOutcome.decoded),
    ]);
    expect(await run(), [
      ('b', BackupProbeOutcome.cooldown),
      ('c', BackupProbeOutcome.decoded),
    ]);
    expect(metadata.map((request) => request.url.host),
        ['b.example', 'c.example', 'c.example']);
    expect(
        media.map((request) => request.url.host), ['c.example', 'c.example']);
  });

  test('changing the active profile during metadata retires the request',
      () async {
    await _save(['b', 'c']);
    final other = await db.createProfile('Another profile');
    details = (request) async {
      await db.useProfile(other.id);
      return _details(request);
    };
    await expectLater(run(), throwsA(isA<HttpRequestCancelled>()));
    expect(metadata.single.url.host, 'b.example');
    expect(media, isEmpty);
    expect(decodes, isEmpty);
  });

  test(
      'revoking a shared grant between details and audio stops the entire test',
      () async {
    final other = await db.createProfile('Another profile');
    final owner = db.forProfile(other.id);
    final shared = Server(
        id: 'shared', profileId: other.id, url: 'https://shared.example');
    await owner.upsertServer(shared);
    await PlaybackInstanceFallback.saveSharing(owner, true);
    await _save([InstanceActivityPreferences.choiceId(shared), 'c']);
    details = (request) async {
      await PlaybackInstanceFallback.saveSharing(owner, false);
      return _details(request);
    };
    await expectLater(run(), throwsA(isA<HttpRequestCancelled>()));
    expect(metadata.single.url.host, 'shared.example');
    expect(media, isEmpty);
    expect(decodes, isEmpty);
  });
}
