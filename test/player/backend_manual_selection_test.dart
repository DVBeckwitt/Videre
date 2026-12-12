import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/media_handler.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/backend_recovery.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:easy_debounce/easy_throttle.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _ManualService extends Service {
  final requested = <BackendPlayback>[];
  final activityRequests = <BackendPlayback>[];
  final playbackOnlyRequests = <bool>[];
  int metadataCalls = 0;
  final started = Completer<void>();
  Completer<void>? hold;
  Object? failure;
  Video? response;

  @override
  Future<Video> getVideo(String videoId,
      {Server? serverOverride,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) async {
    metadataCalls++;
    playbackOnlyRequests.add(loadObserver?.playbackOnly == true);
    final request = BackendPlayback(await db.getCurrentlySelectedServer());
    onBackendRequest?.call(request);
    if (!started.isCompleted) started.complete();
    if (hold != null) await hold!.future;
    if (failure != null) throw failure!;
    return response?.copyWith(backendPlayback: request) ??
        _loaded(videoId, request);
  }

  @override
  Future<Video> getActivityVideo(String videoId, ActivityInstanceRoute route,
      {void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) async {
    final request = BackendPlayback(route.primary,
        activityRoute: route,
        backendRetries: PlaybackInstanceFallback.backendRetries(db));
    activityRequests.add(request);
    playbackOnlyRequests.add(loadObserver?.playbackOnly == true);
    onBackendRequest?.call(request);
    return (response ?? _loaded(videoId, request))
        .copyWith(backendPlayback: request, playbackConnection: request);
  }

  @override
  Future<Video> getVideoForBackend(String videoId, BackendPlayback request,
      {void Function(BackendPlayback request)? onBackendRequest,
      bool Function()? isCurrent,
      bool playbackOnly = false}) async {
    requested.add(request);
    playbackOnlyRequests.add(playbackOnly);
    onBackendRequest?.call(request);
    if (!started.isCompleted) started.complete();
    if (hold != null) await hold!.future;
    if (failure != null) throw failure!;
    return response?.copyWith(backendPlayback: request) ??
        _loaded(videoId, request);
  }

  @override
  Future<Video> getMusicVideoForBackend(String videoId, BackendPlayback request,
          {void Function(BackendPlayback request)? onBackendRequest,
          bool Function()? isCurrent}) =>
      getVideoForBackend(videoId, request,
          onBackendRequest: onBackendRequest, isCurrent: isCurrent);

  @override
  Future<List<SponsorSegment>> getSponsorSegments(
          String videoId, List<SponsorSegmentType> categories) async =>
      [];

  @override
  Future<bool> isLoggedIn() async => false;
}

class _ManualPlayer extends TestPlayerCubit {
  _ManualPlayer(super.initialState, super.settings);

  void seed(PlayerState value) => emit(value);
}

Video _loaded(String id, BackendPlayback request) => Video(
    videoId: id,
    title: id,
    lengthSeconds: 120,
    formatStreams: [],
    adaptiveFormats: [],
    backendPlayback: request);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory documents;
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late _ManualPlayer player;
  late _ManualService manualService;
  late Service previousService;
  late Server preferred;
  late BackendPlayback initial;

  setUp(() async {
    previousService = service;
    service = manualService = _ManualService();
    documents = await Directory.systemTemp.createTemp('videre-player-backend-');
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => documents.path);
    db = await SembastSqfDb.createInMemory();
    final selector = BackendSelector(
      'COMPANION_ID',
      const [BackendOption('a', 'Backend A'), BackendOption('b', 'Backend B')],
      automaticFallback: true,
    );
    preferred = selector.withSelection(
        Server(
            url: 'https://instance.example',
            backendSelector: selector,
            sidCookie: 'SID=test-session',
            authToken: 'test-token',
            customHeaders: {
              'Cookie': 'PREFS=keep; other=keep',
              'X-Custom': 'keep'
            }),
        'a');
    await db.upsertServer(preferred);
    await db.useServer(preferred);
    preferred = await db.getCurrentlySelectedServer();
    await fileDb.useServer(preferred);
    app = TestAppCubit(AppState(0, preferred, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    initial = BackendPlayback(preferred);
    final video = _loaded('video', initial).copyWith(queueEntryId: 'entry-1');
    player = _ManualPlayer(
        PlayerState.init([video]).copyWith(
            currentlyPlaying: video,
            requestedBackend: initial,
            position: const Duration(seconds: 42),
            speed: 1.5,
            isHidden: false,
            isMini: false,
            isPlaying: true),
        settings);
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(player);
  });

  tearDown(() async {
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
    manualService.httpClient.close();
    service = previousService;
    messenger.setMockMethodCallHandler(pathProvider, null);
    await documents.delete(recursive: true);
  });

  const watchFirst = Server(id: 'watch-first', url: 'https://watch.example');

  void pinBackendAccount(Server account) {
    final route = ActivityInstanceRoute.forPlaybackChoice(
        db, InstanceActivity.video, account);
    final request = BackendPlayback(route.primary, activityRoute: route);
    final video = player.state.currentlyPlaying!.copyWith(
        backendPlayback: request, playbackConnection: request, isListed: true);
    player.seed(player.state.copyWith(
        currentlyPlaying: video, videos: [video], requestedBackend: request));
  }

  Future<void> saveBehindAccountChange(
      Future<void> Function() change, Future<void> Function() save) async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final blocker = (db as SembastSqfDb).db.transaction((_) async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    final pending = Future.wait([blocker, change(), save()]);
    release.complete();
    await pending;
  }

  Future<BackendPlayback> watchHandoff(
      {List<Server> backups = const []}) async {
    for (final account in [watchFirst, ...backups]) {
      await db.upsertServer(account);
    }
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.video,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(watchFirst),
            backups: backups.map(InstanceActivityPreferences.choiceId)));
    final plan = await ActivityInstanceRoute.resolve(db, InstanceActivity.video,
        publicContent: true);
    final primary = BackendPlayback(plan.primary, activityRoute: plan);
    final backup = plan.takeNextBackup();
    return (backup == null ? primary : primary.nextInstance(backup))
      ..allowInitialPlaybackHandoff();
  }

  for (final useHls in [false, true]) {
    test('Watch hands off ${useHls ? 'HLS' : 'DASH'} from its Video primary',
        () async {
      final route = await watchHandoff();
      final manifest =
          '${watchFirst.url}/${useHls ? 'index.m3u8' : 'manifest.mpd'}';
      final recording = Video(
          videoId: 'recording01',
          isListed: true,
          lengthSeconds: 120,
          playbackConnection: route,
          playbackSourceId: Object(),
          dashUrl: useHls ? null : manifest,
          hlsUrl: useHls ? manifest : null);

      await player.playVideo([recording], audio: false);

      expect(manualService.metadataCalls, 0);
      expect(manualService.activityRequests, isEmpty);
      final command = player.state.mediaCommand!.value as SwitchVideoValue;
      expect(command.video.playbackConnection, same(route));
      expect(command.video.dashUrl ?? command.video.hlsUrl, manifest);
      expect((await db.getCurrentlySelectedServer()).accountId,
          preferred.accountId);
    });
  }

  test('Listen refreshes a Watch manifest on its Video primary', () async {
    final route = await watchHandoff();
    final recording = Video(
        videoId: 'recording01',
        isListed: true,
        lengthSeconds: 120,
        playbackConnection: route,
        playbackSourceId: Object(),
        dashUrl: '${watchFirst.url}/manifest.mpd');
    final audio = AdaptiveFormat(
        null,
        '128000',
        null,
        '${watchFirst.url}/audio.m4a',
        '140',
        'audio/mp4',
        '',
        '',
        '',
        null,
        null,
        null,
        null);
    manualService.response =
        Video(videoId: recording.videoId, adaptiveFormats: [audio]);

    await player.playVideo([recording], audio: true);

    expect(manualService.metadataCalls, 0);
    final refreshed = manualService.activityRequests.single;
    expect(refreshed.server.accountId, watchFirst.accountId);
    expect(manualService.playbackOnlyRequests, [true]);
    expect(player.state.isAudio, isTrue);
    final command = player.state.mediaCommand!.value as SwitchVideoValue;
    expect(command.video.playbackConnection, same(refreshed));
    expect(command.video.adaptiveFormats!.single.url, audio.url);
  });

  for (final needsNext in [false, true]) {
    test('Listen refreshes an admitted backup handoff, next backup=$needsNext',
        () async {
      const backup = Server(id: 'watch-backup', url: 'https://backup.example');
      const next = Server(id: 'watch-next', url: 'https://next.example');
      final route = await watchHandoff(backups: [backup, if (needsNext) next]);
      expect(route.server, backup);
      final recording = Video(
          videoId: 'recording01',
          title: 'Watch details',
          isListed: true,
          lengthSeconds: 120,
          playbackConnection: route,
          playbackSourceId: Object(),
          dashUrl: '${backup.url}/manifest.mpd');
      final chosen = needsNext ? next : backup;
      final audio = AdaptiveFormat(
          null,
          '128000',
          null,
          '${chosen.url}/audio.m4a',
          '140',
          'audio/mp4',
          '',
          '',
          '',
          null,
          null,
          null,
          null);
      final requested = <String>[];
      final client = MockClient((request) async {
        const headers = {'content-type': 'application/json'};
        if (request.url.path != '/api/v1/videos/${recording.videoId}') {
          return http.Response('[]', 200, request: request, headers: headers);
        }
        requested.add(request.url.origin);
        if (needsNext && request.url.origin == backup.url) {
          return http.Response('{"error":"Instance unavailable"}', 503,
              request: request, headers: headers);
        }
        return http.Response(
            jsonEncode(
                Video(videoId: recording.videoId, adaptiveFormats: [audio])
                    .toJson()),
            200,
            request: request,
            headers: headers);
      });
      addTearDown(client.close);
      service = Service(httpClient: client);

      await player.playVideo([recording], audio: true);

      expect(requested, [backup.url, if (needsNext) next.url]);
      expect(player.state.isAudio, isTrue);
      final command = player.state.mediaCommand!.value as SwitchVideoValue;
      expect(command.video.playbackConnection?.server, chosen);
      expect(command.video.playbackConnection?.activityRoute,
          same(route.activityRoute));
      expect(command.video.adaptiveFormats!.single.url, audio.url);
      expect(command.video.title, recording.title);
    });
  }

  test(
      'Listen refreshes a manifest-only one-off Watch handoff on its chosen instance',
      () async {
    const choice = Server(id: 'one-off', url: 'https://one-off.example');
    await db.upsertServer(choice);
    final plan = ActivityInstanceRoute.forPlaybackChoice(
        db, InstanceActivity.video, choice);
    final route = BackendPlayback(plan.primary, activityRoute: plan)
      ..allowInitialPlaybackHandoff();
    final recording = _loaded('recording01', route).copyWith(
        title: 'Watch details',
        isListed: true,
        playbackConnection: route,
        playbackSourceId: Object(),
        dashUrl: '${choice.url}/manifest.mpd');
    final audio = AdaptiveFormat(
        null,
        '128000',
        null,
        '${choice.url}/audio.m4a',
        '140',
        'audio/mp4',
        '',
        '',
        '',
        null,
        null,
        null,
        null);
    final requested = <String>[];
    final client = MockClient((request) async {
      const headers = {'content-type': 'application/json'};
      if (request.url.path != '/api/v1/videos/${recording.videoId}') {
        return http.Response('[]', 200, request: request, headers: headers);
      }
      requested.add(request.url.origin);
      return http.Response(
          jsonEncode(Video(videoId: recording.videoId, adaptiveFormats: [audio])
              .toJson()),
          200,
          request: request,
          headers: headers);
    });
    addTearDown(client.close);
    service = Service(httpClient: client);

    await player.playVideo([recording], audio: true);

    expect(requested, [choice.url]);
    final command = player.state.mediaCommand!.value as SwitchVideoValue;
    expect(command.video.playbackConnection?.activityRoute, same(plan));
    expect(command.video.adaptiveFormats!.single.url, audio.url);
    expect(command.video.title, recording.title);
  });

  test('a stale Watch handoff refreshes only streams on its Video primary',
      () async {
    final route = await watchHandoff();
    const recommendation = Video(videoId: 'recommended');
    final recording = _loaded('recording01', route).copyWith(
        title: 'Watch details title',
        recommendedVideos: [recommendation],
        isListed: true,
        playbackConnection: route,
        playbackSourceId: Object());
    await PlaybackInstanceFallback.saveBackendRetries(db, 0);

    await player.playVideo([recording], audio: false);

    expect(manualService.metadataCalls, 0);
    final refreshed = manualService.activityRequests.single;
    expect(refreshed.server.accountId, watchFirst.accountId);
    expect(refreshed.backendRetryLimit, 0);
    expect(manualService.playbackOnlyRequests, [true]);
    final command = player.state.mediaCommand!.value as SwitchVideoValue;
    expect(command.video.playbackConnection, same(refreshed));
    expect(command.video.title, 'Watch details title');
    expect(command.video.recommendedVideos, [recommendation]);
  });

  for (final useBackup in [true, false]) {
    test('a new Watch start follows edited backups (backup=$useBackup)',
        () async {
      const oldBackup = Server(id: 'old-backup', url: 'https://old.example');
      const newBackup = Server(id: 'new-backup', url: 'https://new.example');
      final oldRoute = await watchHandoff(backups: [oldBackup]);
      final recording = Video(
          videoId: 'recording01',
          title: 'Watch details',
          isListed: true,
          lengthSeconds: 120,
          playbackConnection: oldRoute,
          playbackSourceId: Object(),
          dashUrl: '${oldBackup.url}/manifest.mpd');
      await db.upsertServer(newBackup);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.video,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(watchFirst),
              backups: [
                if (useBackup) InstanceActivityPreferences.choiceId(newBackup)
              ]));

      final chosen = useBackup ? newBackup : watchFirst;
      final manifest = '${chosen.url}/manifest.mpd';
      final requests = <String>[];
      final client = MockClient((request) async {
        const headers = {'content-type': 'application/json'};
        if (request.url.path != '/api/v1/videos/${recording.videoId}') {
          return http.Response('[]', 200, request: request, headers: headers);
        }
        requests.add(request.url.origin);
        return request.url.origin == chosen.url
            ? http.Response(
                jsonEncode(Video(videoId: recording.videoId, dashUrl: manifest)
                    .toJson()),
                200,
                request: request,
                headers: headers)
            : http.Response('{"error":"Instance unavailable"}', 503,
                request: request, headers: headers);
      });
      addTearDown(client.close);
      service = Service(httpClient: client, wait: (_) async {});

      await player.playVideo([recording], audio: false);

      expect(requests, [
        watchFirst.url,
        if (useBackup) ...[
          watchFirst.url,
          newBackup.url,
        ]
      ]);
      final command = player.state.mediaCommand!.value as SwitchVideoValue;
      expect(command.video.playbackConnection?.server, chosen);
      expect(command.video.dashUrl, manifest);
      expect(command.video.title, recording.title);
      expect((await db.getCurrentlySelectedServer()).accountId,
          preferred.accountId);
    });
  }

  test(
      'manual choice retries current position without changing saved preference',
      () async {
    await player.selectBackend('b',
        expectedVideoId: 'video', expectedRequest: initial);
    final request = manualService.requested.single;
    expect(request.server.backendSelector!.selectedValue(request.server), 'b');
    expect(request.matches(await db.getCurrentlySelectedServer()), isTrue);
    expect((await db.getCurrentlySelectedServer()).customHeaders,
        preferred.customHeaders);
    expect((await fileDb.getCurrentlySelectedServer()).customHeaders,
        preferred.customHeaders);
    expect(player.state.currentlyPlaying!.videoId, 'video');
    expect(player.state.position, const Duration(seconds: 42));
    expect(player.state.speed, 1.5);
    expect(player.state.mediaCommand!.type, MediaCommandType.switchVideo);
    final command = player.state.mediaCommand!.value as SwitchVideoValue;
    expect(command.startAt, const Duration(seconds: 42));
    expect(command.video.backendPlayback, same(request));
    expect(player.state.backendRecovery!.phase, BackendRecoveryPhase.trying);
    expect(player.state.backendRecovery!.alternativeIndex, 0);
  });

  test(
      'save as preferred updates both stores without replacing login or other headers',
      () async {
    await player.selectBackend('b',
        saveAsPreferred: true,
        expectedVideoId: 'video',
        expectedRequest: initial);
    final saved = await db.getCurrentlySelectedServer();
    expect(saved.backendSelector!.selectedValue(saved), 'b');
    expect(saved.sidCookie, preferred.sidCookie);
    expect(saved.authToken, preferred.authToken);
    expect(saved.customHeaders['X-Custom'], 'keep');
    expect(saved.customHeaders['Cookie'], contains('PREFS=keep'));
    expect(saved.customHeaders['Cookie'], contains('other=keep'));
    expect(saved.backendSelector!.automaticFallback, isTrue);
    expect(await fileDb.getCurrentlySelectedServer(), saved);
    expect(app.state.server, saved);
    expect(manualService.requested.single.matches(saved), isTrue);
  });

  test('saving a backend merges a queued login and header refresh', () async {
    final refreshed = preferred.copyWith(
      name: 'Renamed while saving',
      authToken: 'fresh-token',
      sidCookie: 'SID=fresh-session',
      customHeaders: {...preferred.customHeaders, 'X-Custom': 'fresh'},
    );

    await saveBehindAccountChange(() async => db.upsertServer(refreshed),
        () => player.selectBackend('b', saveAsPreferred: true));

    final saved = preferred.backendSelector!.withSelection(refreshed, 'b');
    expect(db.getAccount(preferred.accountId), saved);
    expect(app.state.server, saved);
    expect(await fileDb.getCurrentlySelectedServer(), saved);
    expect(manualService.requested.single.server, saved);
  });

  test('save as preferred cannot recreate a deleted pinned account', () async {
    final pinned = preferred.copyWith(id: 'pinned', inUse: false);
    await db.upsertServer(pinned);
    pinBackendAccount(pinned);

    await saveBehindAccountChange(
        () async => db.deleteServerById(pinned),
        () => expectLater(player.selectBackend('b', saveAsPreferred: true),
            throwsStateError));

    expect(db.getAccount(pinned.accountId), isNull);
    expect(db.getAccount(preferred.accountId), preferred);
    expect(await fileDb.getCurrentlySelectedServer(), preferred);
    expect(app.state.server, preferred);
    expect(manualService.requested, isEmpty);
  });

  test('save as preferred updates only the pinned noncurrent account',
      () async {
    final pinned = preferred.copyWith(id: 'pinned', inUse: false);
    await db.upsertServer(pinned);
    pinBackendAccount(pinned);

    await player.selectBackend('b', saveAsPreferred: true);

    final saved = pinned.backendSelector!.withSelection(pinned, 'b');
    expect(db.getAccount(pinned.accountId), saved);
    expect(db.getAccount(preferred.accountId), preferred);
    expect(await fileDb.getCurrentlySelectedServer(), preferred);
    expect(app.state.server, preferred);
    expect(manualService.requested.single.server, saved);
    expect(
        manualService.requested.single.activityRoute?.isPlaybackChoice, isTrue);
  });

  test('a shared backup cannot change either account backend preference',
      () async {
    final guest = await db.createProfile('Guest');
    final guestDb = db.forProfile(guest.id);
    final backup = preferred.copyWith(
        profileId: guest.id, url: 'https://shared.example', inUse: false);
    await guestDb.upsertServer(backup);
    await PlaybackInstanceFallback.saveSharing(guestDb, true);
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.video,
        InstanceActivityPreference(
            backups: [InstanceActivityPreferences.choiceId(backup)]));
    final route = await ActivityInstanceRoute.resolve(
        db, InstanceActivity.video,
        publicContent: true);
    final attempt = BackendPlayback(route.primary, activityRoute: route)
        .nextInstance(route.takeNextBackup()!);
    final video = player.state.currentlyPlaying!.copyWith(
        backendPlayback: attempt, playbackConnection: attempt, isListed: true);
    player.seed(player.state.copyWith(
        currentlyPlaying: video, videos: [video], requestedBackend: attempt));
    final guestBefore = guestDb.getAccount(backup.accountId);

    await expectLater(
        player.selectBackend('b', saveAsPreferred: true), throwsStateError);

    expect(guestDb.getAccount(backup.accountId), guestBefore);
    expect(db.getAccount(preferred.accountId), preferred);
    expect(await fileDb.getCurrentlySelectedServer(), preferred);
    expect(app.state.server, preferred);
    expect(manualService.requested, isEmpty);
  });

  for (final activity in [InstanceActivity.video, InstanceActivity.music]) {
    test(
        '${activity.name} player saves a preferred backend for its activity account',
        () async {
      final account = preferred.copyWith(id: 'activity-account', inUse: false);
      final selector = account.backendSelector!;
      await db.upsertServer(account);
      await InstanceActivityPreferences.save(
          db,
          activity,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(account)));

      Future<ActivityInstanceRoute> resolve() =>
          ActivityInstanceRoute.resolve(db, activity, publicContent: true);

      final route = await resolve();
      final request = BackendPlayback(route.primary, activityRoute: route);
      final video = _loaded('recording', request).copyWith(
          queueEntryId: 'entry-1',
          isListed: true,
          musicMetadata: activity == InstanceActivity.music
              ? const MusicMetadata(title: 'Song', artist: 'Artist')
              : null);
      player.seed(player.state.copyWith(
          currentlyPlaying: video,
          videos: [video],
          requestedBackend: request,
          isAudio: activity == InstanceActivity.music));

      await player.selectBackend('b',
          saveAsPreferred: true,
          expectedVideoId: video.videoId,
          expectedRequest: request);

      expect(selector.selectedValue(db.getAccount(account.accountId)!), 'b');
      expect(
          manualService.requested.single.server.accountId, account.accountId);
      expect(selector.selectedValue(db.getAccount(preferred.accountId)!), 'a');
      expect(await fileDb.getCurrentlySelectedServer(), preferred);
      expect(app.state.server, preferred);
      final reopened = await resolve();
      expect(reopened.primary.accountId, account.accountId);
      expect(selector.selectedValue(reopened.primary), 'b');
    });
  }

  test(
      'manual retry preserves a paused video and does not announce success at metadata',
      () async {
    player.pause();
    player.seed(player.state.copyWith(isPlaying: false));
    await player.selectBackend('b');
    expect(player.state.isPlaying, isFalse);
    expect(player.state.backendRecovery!.phase, BackendRecoveryPhase.trying);
    player.setEvent(
        const MediaEvent(state: MediaState.playing, type: MediaEventType.play));
    expect(player.state.isPlaying, isFalse);
    expect(player.state.mediaCommand!.type, MediaCommandType.pause);
  });

  test('manual metadata failure stays visible with the requested backend',
      () async {
    manualService.failure = const SocketException('Fixture transport failure');
    await player.selectBackend('b');
    expect(player.state.isClosing, isFalse);
    expect(player.state.isHidden, isFalse);
    expect(player.state.currentlyPlaying!.videoId, 'video');
    expect(player.state.backendRecovery!.phase, BackendRecoveryPhase.failed);
    expect(player.state.requestedBackend!.label, 'Backend B');
    expect(player.state.mediaEvent.state, MediaState.error);
  });

  test('stale picker or changed saved credentials cannot apply a choice',
      () async {
    await expectLater(
        player.selectBackend('b', expectedVideoId: 'other'), throwsStateError);
    await expectLater(
        player.selectBackend('b', expectedRequest: BackendPlayback(preferred)),
        throwsStateError);
    await db.upsertServer(preferred.copyWith(authToken: 'updated-token'));
    await expectLater(
        player.selectBackend('b', expectedRequest: initial), throwsStateError);
    expect(manualService.requested, isEmpty);
    expect(
        (await db.getCurrentlySelectedServer())
            .backendSelector!
            .selectedValue(await db.getCurrentlySelectedServer()),
        'a');
  });

  test('changing video discards a pending manual result and its status',
      () async {
    manualService.hold = Completer<void>();
    final choosing = player.selectBackend('b');
    await manualService.started.future;
    final replacement = _loaded('other', BackendPlayback(preferred));
    await player.playVideo([replacement]);
    manualService.hold!.complete();
    await choosing;
    expect(player.state.currentlyPlaying!.videoId, 'other');
    expect(player.state.requestedBackend, same(replacement.backendPlayback));
    expect(player.state.backendRecovery, isNull);
  });

  test('repeated Retry shares fresh metadata and retains position and entry',
      () async {
    manualService.hold = Completer<void>();
    player.seed(player.state.copyWith(
        isPlaying: false,
        mediaEvent: const MediaEvent(state: MediaState.error)));
    final first = player.retryCurrentVideo();
    final second = player.retryCurrentVideo();
    expect(second, same(first));
    await manualService.started.future;
    expect(manualService.metadataCalls, 1);
    expect(player.state.mediaEvent.state, MediaState.loading);
    manualService.hold!.complete();
    await first;
    final command = player.state.mediaCommand!.value as SwitchVideoValue;
    expect(command.startAt, const Duration(seconds: 42));
    expect(command.video.queueEntryId, 'entry-1');
    expect(player.state.currentQueueId, 'entry-1');
    expect(player.state.position, const Duration(seconds: 42));
    expect(player.state.speed, 1.5);
    expect(player.shouldStartPlayback, isTrue);
  });

  test('a paused occurrence reloads on its temporary instance, then moves on',
      () async {
    const choice = Server(id: 'one-off', url: 'https://one-off.example');
    await db.upsertServer(choice);
    final route = await watchHandoff();
    final current = _loaded('recording01', route).copyWith(
        queueEntryId: 'entry-1',
        isListed: true,
        playbackConnection: route,
        playbackSourceId: Object());
    const next =
        Video(videoId: 'recording01', queueEntryId: 'entry-2', isListed: true);
    player.pause();
    player.seed(player.state.copyWith(
        videos: [current, next],
        currentlyPlaying: current,
        requestedBackend: route,
        playQueue: ListQueue.of(['entry-2']),
        isPlaying: false,
        mediaEvent: const MediaEvent(
            state: MediaState.pause, type: MediaEventType.pause)));
    final requests = <String>[];
    final client = MockClient((request) async {
      const headers = {'content-type': 'application/json'};
      if (request.url.path != '/api/v1/videos/recording01') {
        return http.Response('[]', 200, request: request, headers: headers);
      }
      final origin = request.url.origin;
      requests.add(origin);
      final metadata = Video(
          videoId: current.videoId,
          title: 'Recording',
          isListed: true,
          lengthSeconds: 120,
          hlsUrl: '$origin/stream-${requests.length}.m3u8');
      return http.Response(jsonEncode(metadata.toJson()), 200,
          request: request, headers: headers);
    });
    addTearDown(client.close);
    service = Service(httpClient: client);

    expect(player.canChangePlaybackInstance, isTrue);
    expect(await player.playbackInstanceChoices(), contains(choice));
    await player.selectPlaybackInstance(choice,
        expectedGeneration: player.playbackInstanceChoiceGeneration);
    expect(
        player.state.currentlyPlaying?.hlsUrl, '${choice.url}/stream-1.m3u8');
    expect(player.shouldStartPlayback, isFalse);

    await player.reloadCurrentVideo();

    final refreshed = player.state.mediaCommand!.value as SwitchVideoValue;
    expect(refreshed.video.hlsUrl, '${choice.url}/stream-2.m3u8');
    expect(refreshed.startAt, const Duration(seconds: 42));
    expect(player.state.position, const Duration(seconds: 42));
    expect(player.state.speed, 1.5);
    expect(player.state.currentQueueId, 'entry-1');
    expect(player.state.playQueue.toList(), ['entry-2']);
    expect(player.shouldStartPlayback, isFalse);
    expect(
        (await db.getCurrentlySelectedServer()).accountId, preferred.accountId);

    final advanced = player.stream.firstWhere((state) =>
        state.currentQueueId == 'entry-2' &&
        state.mediaCommand?.type == MediaCommandType.switchVideo);
    player.playNext();
    final nextState = await advanced;
    final command = nextState.mediaCommand!.value as SwitchVideoValue;
    expect(command.video.hlsUrl, '${watchFirst.url}/stream-3.m3u8');
    expect(requests, [choice.url, choice.url, watchFirst.url]);
  });

  group('playlist instance choices', () {
    const choice = Server(id: 'one-off', url: 'https://one-off.example');
    const musicPrimary =
        Server(id: 'music-first', url: 'https://music.example');
    const labels = MusicMetadata(title: 'Catalog song', artist: 'Artist');
    const entries = [
      Video(
          videoId: 'recording01',
          queueEntryId: 'first-copy',
          isListed: true,
          musicMetadata: labels),
      Video(
          videoId: 'recording01',
          queueEntryId: 'second-copy',
          isListed: true,
          musicMetadata: labels),
      Video(
          videoId: 'recording02',
          queueEntryId: 'last',
          isListed: true,
          musicMetadata: labels),
    ];
    late PlaylistReference playlist;

    setUp(() async {
      playlist = PlaylistReference(
          kind: PlaylistSourceKind.public,
          playlistId: 'PLchoices',
          profileId: db.profileId);
      await db.upsertServer(choice);
      await db.upsertServer(musicPrimary);
      await watchHandoff();
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(
              primaryChoice:
                  InstanceActivityPreferences.choiceId(musicPrimary)));
    });

    Future<PlayerState> advanceToLast() {
      EasyThrottle.cancel(skipToVideoThrottleName);
      final advanced = player.stream.firstWhere((state) =>
          state.currentQueueId == 'last' &&
          state.mediaCommand?.type == MediaCommandType.switchVideo);
      player.playNext();
      return advanced.timeout(const Duration(seconds: 3));
    }

    for (final audio in [false, true]) {
      final activity = audio ? InstanceActivity.music : InstanceActivity.video;
      test(
          'fresh ${activity.name} playlist starts its exact duplicate on a temporary instance',
          () async {
        await player.playPlaylistOnInstance(entries, choice,
            reference: playlist,
            startIndex: 1,
            startAt: const Duration(seconds: 15),
            audio: audio,
            expectedGeneration: player.playbackInstanceChoiceGeneration);

        expect(player.playlistReference, playlist);
        expect(player.state.videos.map(playbackQueueId),
            ['first-copy', 'second-copy', 'last']);
        expect(player.state.currentQueueId, 'second-copy');
        expect(player.state.isAudio, audio);
        expect(player.state.currentlyPlaying?.musicMetadata, labels);
        expect(player.state.playedVideos, ['first-copy']);
        expect(player.state.playQueue, ['last']);
        expect(player.state.position, const Duration(seconds: 15));
        final request = manualService.requested.single;
        expect(request.server, choice);
        expect(request.activityRoute?.activity, activity);
        expect(request.activityRoute?.isPlaybackChoice, isTrue);

        await advanceToLast();

        final next = manualService.activityRequests.single;
        expect(next.server, audio ? musicPrimary : watchFirst);
        expect(next.activityRoute?.activity, activity);
        expect(next.activityRoute?.isPlaybackChoice, isFalse);
        expect(player.playlistReference, playlist);
      });
    }

    test('choosing again for the active playlist row preserves pause and edits',
        () async {
      await player.playPlaylist(entries, reference: playlist, audio: false);
      player.removeVideoFromQueue('second-copy');
      player.pause();
      const position = Duration(seconds: 42);
      player.seed(player.state.copyWith(
          position: position,
          isPlaying: false,
          mediaEvent: const MediaEvent(
              state: MediaState.pause, type: MediaEventType.pause)));

      await player.playPlaylistOnInstance(entries, choice,
          reference: playlist,
          startIndex: 0,
          startAt: const Duration(seconds: 5),
          audio: false,
          expectedGeneration: player.playbackInstanceChoiceGeneration);

      final command = player.state.mediaCommand!.value as SwitchVideoValue;
      expect(command.startAt, position);
      expect(player.state.position, position);
      expect(player.shouldStartPlayback, isFalse);
      expect(player.playlistReference, playlist);
      expect(player.state.currentQueueId, 'first-copy');
      expect(player.state.videos.map(playbackQueueId), ['first-copy', 'last']);
      expect(player.state.playedVideos, isEmpty);
      expect(player.state.playQueue, ['last']);
      expect(manualService.requested.single.server, choice);
    });

    test('queued Music choice applies only to the selected duplicate',
        () async {
      await player.playPlaylist(entries,
          reference: playlist, audio: true, fromMusic: true);
      expect(player.state.currentQueueId, 'first-copy');
      expect(player.canSelectQueuedPlaybackInstance('second-copy'), isTrue);
      expect(await player.queuedPlaybackInstanceChoices('second-copy'),
          contains(choice));

      await player.selectQueuedPlaybackInstance('second-copy', choice,
          expectedGeneration: player.playbackInstanceChoiceGeneration);

      expect(player.state.currentQueueId, 'second-copy');
      expect(player.state.playedVideos, ['first-copy']);
      expect(player.state.playQueue, ['last']);
      expect(player.playlistReference, playlist);
      expect(player.state.videos.map(playbackQueueId),
          ['first-copy', 'second-copy', 'last']);
      expect(manualService.requested.single.server, choice);

      await advanceToLast();

      expect(manualService.activityRequests.map((request) => request.server),
          [musicPrimary, musicPrimary]);
      expect(manualService.requested, hasLength(1));
    });

    test('a removed duplicate cannot take over from a late chosen instance',
        () async {
      await player.playPlaylist(entries, reference: playlist, audio: false);
      final mounted = player.state.currentlyPlaying;
      final hold = manualService.hold = Completer<void>();
      addTearDown(() {
        if (!hold.isCompleted) hold.complete();
      });
      final opening = player.selectQueuedPlaybackInstance('second-copy', choice,
          expectedGeneration: player.playbackInstanceChoiceGeneration);
      await manualService.started.future.timeout(const Duration(seconds: 3));

      player.removeVideoFromQueue('second-copy');
      hold.complete();
      await opening;

      expect(manualService.requested.single.server, choice);
      expect(player.state.currentlyPlaying, same(mounted));
      expect(player.state.currentQueueId, 'first-copy');
      expect(player.state.playQueue, ['last']);
      expect(player.playlistReference, playlist);
    });
  });

  for (final audio in [false, true]) {
    test('a browsed ${audio ? 'song' : 'video'} starts on the chosen instance',
        () async {
      const choice = Server(id: 'one-off', url: 'https://one-off.example');
      await db.upsertServer(choice);
      await watchHandoff();
      const labels = MusicMetadata(title: 'Catalog song', artist: 'Artist');
      final original = player.state.currentlyPlaying!;
      final row = original.copyWith(
          title: 'Public listing',
          musicMetadata: audio ? labels : null,
          isListed: null,
          description: null);
      final video = WatchVideoSelection.fromPublicListing(row);
      final activity = audio ? InstanceActivity.music : InstanceActivity.video;
      final preference = InstanceActivityPreferences.preference(db, activity);
      final requests = <String>[];
      final client = MockClient((request) async {
        const headers = {'content-type': 'application/json'};
        if (request.url.path != '/api/v1/videos/${video.videoId}') {
          return http.Response('[]', 200, request: request, headers: headers);
        }
        final origin = request.url.origin;
        requests.add(origin);
        final metadata = Video(
            videoId: video.videoId,
            title: 'Chosen instance',
            description: 'Fresh description',
            lengthSeconds: 180,
            hlsUrl: '$origin/index.m3u8');
        return http.Response(jsonEncode(metadata.toJson()), 200,
            request: request, headers: headers);
      });
      addTearDown(client.close);
      service = Service(httpClient: client);

      expect(player.canPlayVideoOnInstance(row), isFalse);
      expect(await player.playbackInstanceChoicesForVideo(video),
          contains(choice));
      await player.playVideoOnInstance(video, choice,
          expectedGeneration: player.playbackInstanceChoiceGeneration,
          audio: audio);

      expect(requests, [choice.url]);
      expect(player.state.isAudio, audio);
      final current = player.state.currentlyPlaying!;
      expect(current.canRoutePublicly, isTrue);
      expect(current.hlsUrl, '${choice.url}/index.m3u8');
      expect(current.description, 'Fresh description');
      expect(current.title, audio ? labels.title : 'Chosen instance');
      expect(current.playbackConnection?.activityRoute?.activity, activity);
      expect(current.playbackConnection?.activityRoute?.isPlaybackChoice, true);
      expect((await db.getCurrentlySelectedServer()).accountId,
          preferred.accountId);
      final latest = InstanceActivityPreferences.preference(db, activity);
      expect(latest.primaryChoice, preference.primaryChoice);
      expect(latest.backups, preference.backups);

      await player.reloadCurrentVideo();
      expect(requests, [choice.url, choice.url]);
    });
  }

  test('restricted rows and stale pickers never dispatch a chosen request',
      () async {
    const choice = Server(id: 'one-off', url: 'https://one-off.example');
    await db.upsertServer(choice);
    const public = Video(videoId: 'recording01', isListed: true);
    for (final video in [
      public.copyWith(isListed: null),
      public.copyWith(isListed: false),
      public.copyWith(paid: true),
      public.copyWith(premium: true),
      public.copyWith(title: Video.privatePlaceholderTitle),
      WatchVideoSelection.bind(public, preferred),
      public.copyWith(videoId: 'device:track'),
      public.copyWith(downloadPlaybackOnly: true),
      public.copyWith(explicitMusicDownload: 'saved-download'),
    ]) {
      expect(player.canPlayVideoOnInstance(video), isFalse);
      expect(await player.playbackInstanceChoicesForVideo(video), isEmpty);
      await player.playVideoOnInstance(video, choice,
          expectedGeneration: player.playbackInstanceChoiceGeneration);
    }
    final stale = player.playbackInstanceChoiceGeneration;
    player.prepareForInstanceSwitch();
    await player.playVideoOnInstance(public, choice, expectedGeneration: stale);
    expect(manualService.requested, isEmpty);
    expect(player.state.currentQueueId, 'entry-1');
  });

  test('failure on the chosen instance leaves the mounted queue intact',
      () async {
    const choice = Server(id: 'one-off', url: 'https://one-off.example');
    await db.upsertServer(choice);
    const row = Video(videoId: 'recording01', isListed: true);
    final mounted = player.state;
    manualService.failure =
        InvidiousServiceError('Fixture upstream error', statusCode: 500);

    await expectLater(
        player.playVideoOnInstance(row, choice,
            expectedGeneration: player.playbackInstanceChoiceGeneration),
        throwsA(same(manualService.failure)));

    expect(manualService.requested.single.server, choice);
    expect(manualService.activityRequests, isEmpty);
    expect(manualService.metadataCalls, 0);
    expect(player.state, same(mounted));
  });

  test('a chosen response that becomes restricted cannot replace the queue',
      () async {
    const choice = Server(id: 'one-off', url: 'https://one-off.example');
    await db.upsertServer(choice);
    const row = Video(videoId: 'recording01', isListed: true);
    final mounted = player.state;
    manualService.response = row.copyWith(isListed: false);

    await expectLater(
        player.playVideoOnInstance(row, choice,
            expectedGeneration: player.playbackInstanceChoiceGeneration),
        throwsStateError);

    expect(manualService.requested.single.server, choice);
    expect(player.state, same(mounted));
  });

  test('an instance switch fences a late response for a browsed row', () async {
    const choice = Server(id: 'one-off', url: 'https://one-off.example');
    await db.upsertServer(choice);
    const row = Video(videoId: 'recording01', isListed: true);
    final mounted = player.state.currentlyPlaying;
    manualService.hold = Completer<void>();
    final opening = player.playVideoOnInstance(row, choice,
        expectedGeneration: player.playbackInstanceChoiceGeneration);
    await manualService.started.future;

    player.prepareForInstanceSwitch();
    manualService.hold!.complete();
    await opening;

    expect(manualService.requested.single.server, choice);
    expect(player.state.currentlyPlaying, same(mounted));
    expect(player.state.currentQueueId, 'entry-1');
  });

  test('reload cannot fall through to default after chosen account deletion',
      () async {
    const choice = Server(id: 'one-off', url: 'https://one-off.example');
    await db.upsertServer(choice);
    const row = Video(videoId: 'recording01', isListed: true);
    await player.playVideoOnInstance(row, choice,
        expectedGeneration: player.playbackInstanceChoiceGeneration);
    final mounted = player.state.currentlyPlaying;
    await db.deleteServer(choice);

    await player.reloadCurrentVideo();

    expect(manualService.requested.single.server, choice);
    expect(manualService.activityRequests, isEmpty);
    expect(manualService.metadataCalls, 0);
    expect(player.state.currentlyPlaying, same(mounted));
  });

  test('Reload on the saved ChocolateMoo instance requests fresh media',
      () async {
    const account =
        Server(id: 'chocolate', url: 'https://yt.chocolatemoo53.com');
    await db.upsertServer(account);
    await db.useServer(account);
    final loaded = BackendPlayback(await db.getCurrentlySelectedServer());
    final current = _loaded('recording01', loaded).copyWith(
        queueEntryId: 'entry-1',
        isListed: true,
        playbackConnection: loaded,
        playbackSourceId: Object());
    player.pause();
    player.seed(player.state.copyWith(
        videos: [current],
        currentlyPlaying: current,
        requestedBackend: loaded,
        isPlaying: false,
        mediaEvent: const MediaEvent(state: MediaState.pause)));
    expect(loaded.requiresFreshMedia, isFalse);

    await player.reloadCurrentVideo();

    final command = player.state.mediaCommand!.value as SwitchVideoValue;
    final refreshed = command.video.backendPlayback!;
    expect(refreshed.requiresFreshMedia, isTrue);
    expect(refreshed.preferredServer.accountId, account.accountId);
    expect(manualService.metadataCalls, 1);
    expect(command.startAt, const Duration(seconds: 42));
    expect(player.shouldStartPlayback, isFalse);
  });

  test('a public Watch HTTP 500 keeps the one-off instance action reachable',
      () async {
    const recording =
        Video(videoId: 'recording01', queueEntryId: 'entry-1', isListed: true);
    const choice = Server(id: 'one-off', url: 'https://one-off.example');
    await db.upsertServer(choice);
    manualService.failure =
        InvidiousServiceError('Fixture upstream error', statusCode: 500);

    await player.playVideo([recording]);

    expect(player.state.mediaEvent.state, MediaState.error);
    expect(player.state.currentQueueId, 'entry-1');
    expect(player.state.isHidden, isFalse);
    expect(player.canChangePlaybackInstance, isTrue);

    manualService.failure = null;
    manualService.response = _loaded(recording.videoId, initial)
        .copyWith(isListed: true, hlsUrl: '${choice.url}/stream.m3u8');
    await player.selectPlaybackInstance(choice,
        expectedGeneration: player.playbackInstanceChoiceGeneration);

    expect(manualService.requested.single.server, choice);
    expect(player.state.currentQueueId, 'entry-1');
    expect(player.state.currentlyPlaying?.hlsUrl, '${choice.url}/stream.m3u8');
    expect(player.shouldStartPlayback, isTrue);
  });

  test('a temporary Watch details source hands off to playback once', () async {
    const choice = Server(id: 'one-off', url: 'https://one-off.example');
    const id = 'recording01';
    await db.upsertServer(choice);
    await watchHandoff();
    final route = ActivityInstanceRoute.forPlaybackChoice(
        db, InstanceActivity.video, choice);
    final visited = <String>[];
    final client = MockClient((request) async {
      const headers = {'content-type': 'application/json'};
      if (request.url.path != '/api/v1/videos/$id') {
        return http.Response('[]', 200, request: request, headers: headers);
      }
      final origin = request.url.origin;
      visited.add(origin);
      final metadata = Video(
          videoId: id,
          title: 'Recording',
          isListed: true,
          lengthSeconds: 120,
          hlsUrl: '$origin/index.m3u8');
      return http.Response(jsonEncode(metadata.toJson()), 200,
          request: request, headers: headers);
    });
    addTearDown(client.close);
    service = Service(httpClient: client);
    final fromWatch = await service.getActivityVideo(id, route);
    fromWatch.playbackConnection!.allowInitialPlaybackHandoff();

    await player.playVideo([fromWatch], audio: false);
    expect(player.state.currentlyPlaying?.hlsUrl, '${choice.url}/index.m3u8');
    expect(visited, [choice.url]);

    await player.playVideo([fromWatch], audio: false);
    expect(
        player.state.currentlyPlaying?.hlsUrl, '${watchFirst.url}/index.m3u8');
    expect(visited, [choice.url, watchFirst.url]);
  });

  test('Retry keeps Watch details across a failed refresh and success',
      () async {
    const originalRelated = Video(videoId: 'first', title: 'First related');
    const newRelated = Video(videoId: 'different', title: 'Different related');
    final current = player.state.currentlyPlaying!.copyWith(
      title: 'Visible title',
      description: 'Visible description',
      recommendedVideos: [originalRelated],
      playbackSourceId: Object(),
    );
    player.seed(player.state.copyWith(currentlyPlaying: current));
    manualService.failure = StateError('Metadata unavailable');

    await player.retryCurrentVideo();

    expect(player.state.mediaEvent.state, MediaState.error);
    expect(player.state.currentlyPlaying!.recommendedVideos, [originalRelated]);
    manualService.failure = null;
    final signedStream = FormatStream('https://instance.example/latest.mp4',
        '18', 'video/mp4', 'medium', null, null, null, null, null);
    manualService.response = _loaded('video', initial).copyWith(
      title: 'Unprocessed title',
      formatStreams: [signedStream],
      recommendedVideos: [newRelated],
      playbackSourceId: Object(),
    );

    await player.retryCurrentVideo();

    expect(manualService.playbackOnlyRequests, [true, true]);
    final updated = player.state.currentlyPlaying!;
    expect(updated.title, current.title);
    expect(updated.description, current.description);
    expect(updated.recommendedVideos, [originalRelated]);
    expect(updated.playbackSourceId, manualService.response!.playbackSourceId);
    final command = player.state.mediaCommand!.value as SwitchVideoValue;
    expect(command.video.formatStreams, [signedStream]);
  });

  test('Retry can fill in Watch details after an initial metadata failure',
      () async {
    const pending = Video(videoId: 'video', queueEntryId: 'entry-1');
    const related = Video(videoId: 'related', title: 'Related result');
    player.seed(player.state.copyWith(
        videos: [pending], currentlyPlaying: pending, requestedBackend: null));
    manualService.response =
        _loaded('video', initial).copyWith(recommendedVideos: [related]);

    await player.retryCurrentVideo();

    expect(manualService.playbackOnlyRequests, [false]);
    expect(player.state.currentlyPlaying!.recommendedVideos, [related]);
  });

  for (final withNext in [false, true]) {
    test('failed Retry retains current item with next entry $withNext',
        () async {
      final current = player.state.currentlyPlaying!;
      final next = _loaded('next', initial).copyWith(queueEntryId: 'entry-2');
      player.seed(player.state.copyWith(
          videos: [current, if (withNext) next],
          playQueue: ListQueue.of([if (withNext) 'entry-2']),
          playedVideos: ['earlier'],
          mediaEvent: const MediaEvent(state: MediaState.error)));
      final queue = player.state.videos;
      manualService.failure = StateError('Metadata unavailable');
      await player.retryCurrentVideo();
      expect(manualService.metadataCalls, 1);
      expect(player.state.videos, queue);
      expect(player.state.playQueue.toList(), [if (withNext) 'entry-2']);
      expect(player.state.playedVideos, ['earlier']);
      expect(player.state.currentQueueId, 'entry-1');
      expect(player.state.position, const Duration(seconds: 42));
      expect(player.state.mediaEvent.state, MediaState.error);
      expect(player.state.isClosing, isFalse);
      expect(player.state.isHidden, isFalse);
      expect(player.state.isPlaying, isFalse);

      manualService.failure = null;
      await player.retryCurrentVideo();
      expect(manualService.metadataCalls, 2);
      expect(player.state.currentQueueId, 'entry-1');
      expect(player.state.position, const Duration(seconds: 42));
    });
  }

  test('Pause during manual Retry prevents resumed autoplay', () async {
    manualService.hold = Completer<void>();
    player.seed(player.state.copyWith(isPlaying: false));
    final retry = player.retryCurrentVideo();
    await manualService.started.future;
    player.pause();
    manualService.hold!.complete();
    await retry;
    expect(player.shouldStartPlayback, isFalse);
    player.setEvent(
        const MediaEvent(state: MediaState.playing, type: MediaEventType.play));
    expect(player.state.isPlaying, isFalse);
    expect(player.state.mediaCommand!.type, MediaCommandType.pause);
  });

  test('Retry retains a per-video manual backend with a fresh bounded budget',
      () async {
    final manual = BackendPlayback.manual(preferred, 'b');
    player.seed(player.state.copyWith(
        currentlyPlaying:
            player.state.currentlyPlaying!.copyWith(backendPlayback: manual),
        requestedBackend: manual,
        mediaEvent: const MediaEvent(state: MediaState.error)));
    await player.retryCurrentVideo();
    final request = manualService.requested.single;
    expect(request, isNot(same(manual)));
    expect(request.manualSelection, isTrue);
    expect(request.server.backendSelector!.selectedValue(request.server), 'b');
    expect(request.retryIndex, 0);
    expect(request.retries, 0);
    expect(request.next()!.next(), isNull);
    expect(manualService.metadataCalls, 0);
    expect(player.state.currentQueueId, 'entry-1');
    expect(player.state.position, const Duration(seconds: 42));
    expect((await db.getCurrentlySelectedServer()).customHeaders,
        preferred.customHeaders);
  });

  test('Retry uses fresh account metadata after its manual snapshot changes',
      () async {
    final manual = BackendPlayback.manual(preferred, 'b');
    player.seed(player.state.copyWith(
        currentlyPlaying:
            player.state.currentlyPlaying!.copyWith(backendPlayback: manual),
        requestedBackend: manual));
    await db.upsertServer(preferred.copyWith(authToken: 'updated-token'));
    await player.retryCurrentVideo();
    expect(manualService.requested, isEmpty);
    expect(manualService.metadataCalls, 1);
    expect(player.state.currentlyPlaying!.backendPlayback!.server.authToken,
        'updated-token');
  });

  test('manual Retry preserves a seek made while metadata is pending',
      () async {
    manualService.hold = Completer<void>();
    final retry = player.retryCurrentVideo();
    await manualService.started.future;
    player.seek(const Duration(seconds: 73));
    manualService.hold!.complete();
    await retry;
    final command = player.state.mediaCommand!.value as SwitchVideoValue;
    expect(command.startAt, const Duration(seconds: 73));
    expect(player.state.position, const Duration(seconds: 73));
  });

  test('another selection invalidates a pending Retry result', () async {
    manualService.hold = Completer<void>();
    final retry = player.retryCurrentVideo();
    await manualService.started.future;
    final next = _loaded('next', initial).copyWith(queueEntryId: 'entry-2');
    await player.playVideo([next]);
    manualService.hold!.complete();
    await retry;
    expect(player.state.currentlyPlaying!.videoId, 'next');
    expect(player.state.mediaEvent.state, isNot(MediaState.error));
    expect(manualService.metadataCalls, 1);
  });

  test('offline Retry keeps position without fetching online metadata',
      () async {
    const downloaded = DownloadedVideo(
        videoId: 'saved',
        title: 'Saved video',
        lengthSeconds: 120,
        quality: '720p');
    player.seed(player.state.copyWith(
        currentlyPlaying: null,
        videos: [],
        offlineCurrentlyPlaying: downloaded,
        offlineVideos: [downloaded],
        mediaEvent: const MediaEvent(state: MediaState.error)));
    await player.retryCurrentVideo();
    expect(manualService.metadataCalls, 0);
    expect(player.state.offlineCurrentlyPlaying, downloaded);
    expect(
        player.state.mediaCommand!.type, MediaCommandType.switchToOfflineVideo);
    expect(player.state.startAt, const Duration(seconds: 42));
    expect(player.state.position, const Duration(seconds: 42));
  });
}
