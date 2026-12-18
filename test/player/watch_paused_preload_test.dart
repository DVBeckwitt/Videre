import 'dart:async';
import 'dart:convert';

import 'package:clipious/globals.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/services/paused_media_decoder_slot.dart';
import 'package:clipious/player/states/video_player.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:river_player/river_player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const server = Server(url: 'https://instance.example', inUse: true);
  const id = 'aqz-KE-bpKQ';
  const response = {
    'videoId': id,
    'title': 'Public test video',
    'isListed': true,
    'liveNow': false,
    'lengthSeconds': 630,
    'dashUrl': '/api/manifest/dash/id/$id',
  };

  setUp(() async {
    final database = await SembastSqfDb.createInMemory();
    db = database;
    await db.upsertServer(server);
    addTearDown(database.close);
  });

  test('sharing a slot retires only its own decoder', () {
    final first = PausedMediaDecoderSlot.tryAcquire()!;
    expect(PausedMediaDecoderSlot.tryAcquire(), isNull);
    first.release();
    final second = PausedMediaDecoderSlot.tryAcquire()!;
    addTearDown(second.release);
    first.release();
    expect(PausedMediaDecoderSlot.tryAcquire(), isNull);
  });

  test('ready unscoped Watch metadata is offered to the confirmed tap',
      () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      return http.Response(jsonEncode(response), 200, request: request);
    });
    addTearDown(client.close);
    final api = Service(httpClient: client);
    final offer = await api.readWatchPreviewMetadata(
        id, BackendPlayback(server), HttpRequestCancellation(),
        isCurrent: () => true, networkAllowed: () async => true);
    final candidate = offer?.video;
    expect(candidate, isNotNull);
    expect(requests, hasLength(1));
    expect(requests.single.followRedirects, isFalse);
    expect(requests.single.url.origin, server.url);
    final fields = requests.single.url.queryParameters['fields']!.split(',');
    expect(fields, containsAll(['isListed', 'liveNow', 'adaptiveFormats']));
    expect(fields, isNot(contains('recommendedVideos')));
    expect(fields, isNot(contains('description')));

    WatchDetailsLoader? details;
    final selected = await api.getVideo(id,
        loadObserver: VideoLoadObserver(
            isCurrent: () => true,
            onRetry: () => fail('A ready route unexpectedly retried'),
            preparedWatch: (request) {
              expect(request.server, candidate!.playbackConnection!.server);
              return candidate;
            },
            onWatchDetails: (load) => details = load));
    expect(requests, hasLength(1));
    expect(selected.videoId, id);
    expect(selected.playbackSourceId, isNotNull);
    expect(selected.playbackConnection?.server, server);
    expect(details, isNotNull);
  });

  test('exact scoped Watch metadata survives a decoder miss', () async {
    const backup = Server(url: 'https://backup.example');
    await db.upsertServer(backup);
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.video,
        InstanceActivityPreference(
            backups: [InstanceActivityPreferences.choiceId(backup)]));
    final route = await ActivityInstanceRoute.resolve(
        db, InstanceActivity.video,
        publicContent: true);
    expect(route.requiresScopedPlayback, isTrue);
    expect(route.backups.single.url, backup.url);
    final source = BackendPlayback(route.primary, activityRoute: route);
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      return http.Response(jsonEncode(response), 200, request: request);
    });
    addTearDown(client.close);
    final api = Service(httpClient: client);
    final offer = await api.readWatchPreviewMetadata(
        id, source, HttpRequestCancellation(),
        isCurrent: () => true, networkAllowed: () async => true);
    expect(offer, isNotNull);
    final candidate = offer!.video;
    final ticket = WatchPreparedSelection(candidate, source, () => true,
        reusableFor: offer.remaining);
    addTearDown(ticket.close);
    final tap = WatchVideoSelection.fromVideo(candidate);
    expect(ticket.decoderReady, isFalse);
    expect(ticket.confirm(tap), isTrue);
    expect(ticket.confirm(tap), isFalse);

    final selectedRoute = await ActivityInstanceRoute.resolve(
        db, InstanceActivity.video,
        publicContent: true);
    final selected = await api.getActivityVideo(id, selectedRoute,
        loadObserver: VideoLoadObserver(
          isCurrent: () => true,
          onRetry: () => fail('The prepared metadata unexpectedly retried'),
          onWatchDetails: (_) {},
          preparedWatch: (request) =>
              WatchPreparedSelection.metadataFor(tap, id, request),
        ));
    expect(selected.videoId, id);
    expect(selected.playbackConnection?.activityRoute?.backups.single.url,
        backup.url);
    expect(requests, hasLength(1));
    expect(requests.single.url.origin, server.url);
    expect(WatchPreparedSelection.metadataFor(tap, id, source), isNull);
  });

  test('a scoped offer rejects a changed backup preference or revoked consent',
      () async {
    const firstBackup = Server(url: 'https://backup1.example');
    const otherBackup = Server(url: 'https://backup2.example');
    await db.upsertServer(firstBackup);
    await db.upsertServer(otherBackup);
    Future<void> choose(Server backup) => InstanceActivityPreferences.save(
        db,
        InstanceActivity.video,
        InstanceActivityPreference(
            backups: [InstanceActivityPreferences.choiceId(backup)]));
    Future<BackendPlayback> route() async {
      final activity = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: true);
      return BackendPlayback(activity.primary, activityRoute: activity);
    }

    await choose(firstBackup);
    final preparedRoute = await route();
    final video =
        Video.fromJson(response).copyWith(playbackConnection: preparedRoute);
    var consent = true;
    final ticket = WatchPreparedSelection(video, preparedRoute, () => consent);
    addTearDown(ticket.close);
    final tap = WatchVideoSelection.fromVideo(video);
    expect(ticket.confirm(tap), isTrue);
    await choose(otherBackup);
    expect(WatchPreparedSelection.metadataFor(tap, id, await route()), isNull);

    final nextRoute = await route();
    final next = video.copyWith(playbackConnection: nextRoute);
    final nextTicket = WatchPreparedSelection(next, nextRoute, () => consent);
    addTearDown(nextTicket.close);
    final nextTap = WatchVideoSelection.fromVideo(next);
    expect(nextTicket.confirm(nextTap), isTrue);
    consent = false;
    expect(WatchPreparedSelection.metadataFor(nextTap, id, nextRoute), isNull);
  });

  test(
      'a Watch preview admits only the indexed first source on known instance media',
      () {
    const video = Video(videoId: id, isListed: true);
    const v = 'https://instance.example/videoplayback?itag=244';
    const a = 'https://instance.example/videoplayback?itag=258';
    const foreign = 'https://unapproved.example/videoplayback?itag=258';
    BetterPlayerDataSource source(String audio, {bool knownAudio = true}) =>
        BetterPlayerDataSource(BetterPlayerDataSourceType.network,
            'https://instance.example/api/manifest/dash/id/$id',
            videoFormat: BetterPlayerVideoFormat.dash,
            inlineDashManifest:
                '<MPD><BaseURL>$v</BaseURL><BaseURL>$audio</BaseURL></MPD>',
            playbackCache: {
              'resources': [
                {'url': v, 'manifest': false},
                if (knownAudio) {'url': audio, 'manifest': false},
              ],
            });
    final valid = watchPausedSourceAdmission(video, source(a), server);
    expect(valid.uris, {v, a});
    expect(valid.reason, 'indexedDash');
    expect(
        watchPausedSourceAdmission(video, source(a, knownAudio: false), server)
            .reason,
        'unknownMediaResource');
    expect(watchPausedSourceAdmission(video, source(foreign), server).reason,
        'foreignMediaResource');
    final unresolved = BetterPlayerDataSource(
        BetterPlayerDataSourceType.network,
        'https://instance.example/api/manifest/dash/id/$id',
        videoFormat: BetterPlayerVideoFormat.dash);
    expect(watchPausedSourceAdmission(video, unresolved, server).reason,
        'unsupportedFirstSource');
  });

  test('a preview Retry-After is honored by the subsequent Watch tap',
      () async {
    var dispatches = 0;
    final client = MockClient((request) async {
      dispatches++;
      return http.Response('{"error":"Too many requests"}', 429,
          headers: {'retry-after': '30', 'content-type': 'application/json'},
          request: request);
    });
    addTearDown(client.close);
    final api = Service(httpClient: client);
    final preview = await api.readWatchPreviewMetadata(
        id, BackendPlayback(server), HttpRequestCancellation(),
        isCurrent: () => true, networkAllowed: () async => true);
    expect(preview, isNull);
    expect(api.recordingRetryCooldown(server), isNotNull);
    await expectLater(
        api.getVideo(id,
            loadObserver: VideoLoadObserver(
                isCurrent: () => true,
                onRetry: () => fail('A cooling-down route tried again'),
                onWatchDetails: (_) => fail('A refused preview was admitted'))),
        throwsA(isA<RecordingRetryCooldown>()));
    expect(dispatches, 1);
  });

  for (final (fields, headers) in [
    (const <String, Object?>{}, {'cache-control': 'no-store'}),
    (const <String, Object?>{}, {'cache-control': 'no-cache'}),
    (const <String, Object?>{}, {'cache-control': 'must-revalidate'}),
    (const <String, Object?>{}, {'cache-control': 'max-age=3', 'age': '4'}),
    (const <String, Object?>{}, {'pragma': 'no-cache'}),
    ({'isShort': true}, const <String, String>{}),
    ({'description': 'x' * (512 * 1024)}, const <String, String>{}),
    (
      {'dashUrl': '/api/manifest/dash/id/$id?expire=invalid'},
      const <String, String>{}
    ),
  ]) {
    test(
        'a preview respects response reuse restrictions '
        '(headers=$headers, fields=${fields.keys})', () async {
      var dispatches = 0;
      final client = MockClient((request) async {
        dispatches++;
        return http.Response(jsonEncode({...response, ...fields}), 200,
            headers: headers, request: request);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      final preview = await api.readWatchPreviewMetadata(
          id, BackendPlayback(server), HttpRequestCancellation(),
          isCurrent: () => true, networkAllowed: () async => true);
      expect(preview, isNull);
      expect(dispatches, 1);
    });
  }

  test('a Watch confirmation cannot extend the original metadata expiry',
      () async {
    var now = DateTime.utc(2026, 12, 17);
    final client = MockClient((request) async => http.Response(
        jsonEncode(response), 200,
        request: request, headers: {'cache-control': 'max-age=6', 'age': '4'}));
    addTearDown(client.close);
    final api = Service(httpClient: client, now: () => now);
    final route = BackendPlayback(server);
    final offer = (await api.readWatchPreviewMetadata(
        id, route, HttpRequestCancellation(),
        isCurrent: () => true, networkAllowed: () async => true))!;
    expect(offer.remaining(), const Duration(seconds: 2));
    final ticket = WatchPreparedSelection(offer.video, route, () => true,
        reusableFor: offer.remaining);
    addTearDown(ticket.close);
    now = now.add(const Duration(seconds: 1));
    final tap = WatchVideoSelection.fromVideo(offer.video);
    expect(ticket.confirm(tap), isTrue);
    expect(ticket.remainingLifetime, const Duration(seconds: 1));
    now = now.add(const Duration(seconds: 1));
    expect(ticket.isCurrent, isFalse);
    expect(WatchPreparedSelection.metadataFor(tap, id, route), isNull);
  });

  test('a prepared Watch offer expires before the signed stream URL', () async {
    var now = DateTime.utc(2026, 12, 17);
    final expires = now.millisecondsSinceEpoch ~/ 1000 + 8;
    final client = MockClient((request) async => http.Response(
        jsonEncode({
          ...response,
          'dashUrl': '/api/manifest/dash/id/$id?expire=$expires',
        }),
        200,
        request: request));
    addTearDown(client.close);
    final api = Service(httpClient: client, now: () => now);
    final metadata = (await api.readWatchPreviewMetadata(
        id, BackendPlayback(server), HttpRequestCancellation(),
        isCurrent: () => true, networkAllowed: () async => true))!;
    expect(metadata.remaining(), const Duration(seconds: 3));
    now = now.add(const Duration(seconds: 4));
    expect(metadata.remaining(), lessThanOrEqualTo(Duration.zero));
    expect(
        await api.readWatchPreviewMetadata(
            id, BackendPlayback(server), HttpRequestCancellation(),
            isCurrent: () => true, networkAllowed: () async => true),
        isNull);
  });

  test('a raw Watch preview 429 defers speculation without rotating the tap',
      () async {
    var dispatches = 0;
    final client = MockClient((request) async {
      dispatches++;
      return dispatches == 1
          ? http.Response('{"error":"Too many requests"}', 429,
              request: request)
          : http.Response(jsonEncode(response), 200, request: request);
    });
    addTearDown(client.close);
    final api = Service(httpClient: client, now: () => DateTime.utc(2026));
    Future<WatchPreviewOffer?> preview() => api.readWatchPreviewMetadata(
        id, BackendPlayback(server), HttpRequestCancellation(),
        isCurrent: () => true, networkAllowed: () async => true);
    expect(await preview(), isNull);
    expect(api.recordingRetryCooldown(server), isNull);
    expect(api.musicSpeculationCooldown(server), const Duration(seconds: 30));
    expect(await preview(), isNull);
    expect(dispatches, 1);

    final selected = await api.getVideo(id,
        loadObserver: VideoLoadObserver(
            isCurrent: () => true,
            onRetry: () => fail('An explicitly selected route retried'),
            onWatchDetails: (_) {}));
    expect(selected.playbackConnection?.server, server);
    expect(dispatches, 2);
  });

  test(
      'a received Retry-After survives loss of unmetered Wi-Fi '
      'and an unfinished error body', () async {
    var unmetered = true;
    final body = StreamController<List<int>>();
    addTearDown(body.close);
    final client = MockClient.streaming((request, _) async {
      unmetered = false;
      return http.StreamedResponse(body.stream, 503,
          request: request, headers: {'retry-after': '40'});
    });
    addTearDown(client.close);
    final api = Service(httpClient: client, now: () => DateTime.utc(2026));
    final preview = await api.readWatchPreviewMetadata(
        id, BackendPlayback(server), HttpRequestCancellation(),
        isCurrent: () => true, networkAllowed: () async => unmetered);
    expect(preview, isNull);
    expect(api.recordingRetryCooldown(server), const Duration(seconds: 40));
  });

  test('previews decline revoked consent, private media and redirects',
      () async {
    var dispatches = 0;
    final started = Completer<void>();
    final release = Completer<void>();
    final client = MockClient((request) async {
      dispatches++;
      return switch (dispatches) {
        1 => http.Response(jsonEncode({...response, 'isListed': false}), 200,
            request: request),
        2 => http.Response('', 302,
            headers: {'location': 'https://third-party.example/private'},
            request: request),
        _ => await (() async {
            started.complete();
            await release.future;
            return http.Response(jsonEncode(response), 200, request: request);
          })(),
      };
    });
    addTearDown(client.close);
    final api = Service(httpClient: client);
    final route = BackendPlayback(server);
    final cancel = HttpRequestCancellation();
    var consent = false;
    Future<Object?> preview() => api.readWatchPreviewMetadata(id, route, cancel,
        isCurrent: () => consent, networkAllowed: () async => true);

    expect(await preview(), isNull);
    expect(dispatches, 0);
    consent = true;
    expect(await preview(), isNull);
    expect(await preview(), isNull);
    expect(dispatches, 2);
    final pending = preview();
    await started.future;
    consent = false;
    cancel.cancel();
    release.complete();
    expect(await pending, isNull);
    expect(dispatches, 3);
  });

  test('native network admission is checked before dispatch', () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      return http.Response(jsonEncode(response), 200, request: request);
    });
    addTearDown(client.close);
    final api = Service(httpClient: client);
    var checks = 0;
    final preview = await api.readWatchPreviewMetadata(
        id, BackendPlayback(server), HttpRequestCancellation(),
        isCurrent: () => true,
        networkAllowed: () async {
          checks++;
          return false;
        });

    expect(preview, isNull);
    expect(checks, 1);
    expect(requests, isEmpty);
  });

  test('a metered network transition prevents retaining Watch metadata',
      () async {
    var unmetered = true;
    var checks = 0;
    var dispatches = 0;
    final client = MockClient((request) async {
      dispatches++;
      unmetered = false;
      return http.Response(jsonEncode(response), 200, request: request);
    });
    addTearDown(client.close);
    final api = Service(httpClient: client);
    final preview = await api.readWatchPreviewMetadata(
        id, BackendPlayback(server), HttpRequestCancellation(),
        isCurrent: () => true,
        networkAllowed: () async {
          checks++;
          return unmetered;
        });

    expect(dispatches, 1);
    expect(checks, 2);
    expect(preview, isNull);
  });

  test('cancellation during network admission prevents dispatch', () async {
    final checking = Completer<void>();
    final release = Completer<void>();
    final cancellation = HttpRequestCancellation();
    var dispatches = 0;
    final client = MockClient((request) async {
      dispatches++;
      return http.Response(jsonEncode(response), 200, request: request);
    });
    addTearDown(client.close);
    final api = Service(httpClient: client);
    final pending =
        api.readWatchPreviewMetadata(id, BackendPlayback(server), cancellation,
            isCurrent: () => true,
            networkAllowed: () async {
              checking.complete();
              await release.future;
              return true;
            });
    await checking.future;
    cancellation.cancel();
    release.complete();

    expect(await pending, isNull);
    expect(dispatches, 0);
  });
}
