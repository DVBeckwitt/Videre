import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
// ignore: depend_on_referenced_packages
import 'package:audio_service_platform_interface/audio_service_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:audio_service_platform_interface/method_channel_audio_service.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/comments/states/comments.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/media_handler.dart';
import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/download_playback_provenance.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/player/models/playback_session.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/player/models/recording_playback_failure.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/states/video_player.dart';
import 'package:clipious/player/views/components/player.dart' as widgets;
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/db/dearrow_cache.dart';
import 'package:clipious/videos/models/dislike.dart';
import 'package:clipious/videos/models/caption.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/states/video.dart';
import 'package:clipious/videos/views/components/backend_status.dart';
import 'package:clipious/videos/views/components/watch_recording_failure.dart';
import 'package:clipious/player/views/components/backend_request_indicator.dart';
import 'package:clipious/player/views/components/backend_retry_notice.dart';
import 'package:river_player/river_player.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../test_app_cubit.dart';
import '../../test_player_cubit.dart';
import '../../test_settings_cubit.dart';

class FakeService extends Service {
  @override
  Future<Video> getVideo(String videoId,
          {Server? serverOverride,
          VideoLoadObserver? loadObserver,
          void Function(BackendPlayback request)? onBackendRequest}) async =>
      Video(videoId: videoId, adaptiveFormats: [], formatStreams: []);

  @override
  Future<Dislike> getDislikes(String videoId) async {
    throw Error();
  }

  @override
  Future<bool> isLoggedIn() async => false;
}

class FailingVideoService extends FakeService {
  @override
  Future<Video> getVideo(String videoId,
          {Server? serverOverride,
          VideoLoadObserver? loadObserver,
          void Function(BackendPlayback request)? onBackendRequest}) async =>
      throw StateError('Instance unavailable');
}

class _PreparationGateService extends Service {
  _PreparationGateService({super.now, super.wait, super.httpClient});

  Future<void> Function(Server?)? onPreparing;

  @override
  Future<Server> preparePlaybackServer({Server? serverOverride}) async {
    await onPreparing?.call(serverOverride);
    return super.preparePlaybackServer(serverOverride: serverOverride);
  }
}

class _PendingLoginService extends Service {
  _PendingLoginService({required super.httpClient});

  final checking = Completer<void>();
  final login = Completer<bool>();

  @override
  Future<bool> isLoggedIn() {
    if (!checking.isCompleted) checking.complete();
    return login.future;
  }
}

class MetadataStatusPlayerCubit extends TestPlayerCubit {
  MetadataStatusPlayerCubit(super.initialState, super.settings);

  void showState(PlayerState value) => emit(value);
}

class ControlledMetadataService extends FakeService {
  final responses = <Completer<Video>>[];
  final observers = <void Function(BackendPlayback)?>[];
  final loadObservers = <VideoLoadObserver?>[];
  final backupStarted = Completer<void>();
  final backupResponse = Completer<Video?>();
  final backupRequests = <Video>[];
  bool Function()? backupCurrent;
  Completer<void>? _nextRequest;

  Future<void> waitForRequests(int count) async {
    while (responses.length < count) {
      await (_nextRequest ??= Completer<void>()).future;
    }
  }

  Server? eligibleBackup;
  final explicitAttempts = <Server>[];
  final explicitResponse = Completer<Video?>();

  @override
  Future<Video> getVideo(String videoId,
      {Server? serverOverride,
      VideoLoadObserver? loadObserver,
      void Function(BackendPlayback request)? onBackendRequest}) {
    final response = Completer<Video>();
    responses.add(response);
    observers.add(onBackendRequest);
    loadObservers.add(loadObserver);
    _nextRequest?.complete();
    _nextRequest = null;
    return response.future;
  }

  @override
  Future<Video> getActivityVideo(String videoId, ActivityInstanceRoute route,
          {void Function(BackendPlayback request)? onBackendRequest,
          VideoLoadObserver? loadObserver}) =>
      getVideo(videoId,
          onBackendRequest: onBackendRequest, loadObserver: loadObserver);

  @override
  Future<Video?> fetchPlaybackInstanceFallback(Video original,
      {required bool Function() isCurrent,
      MissingMusicPlaybackRecovery? missingMusic}) {
    backupRequests.add(original);
    backupCurrent = isCurrent;
    if (!backupStarted.isCompleted) backupStarted.complete();
    return backupResponse.future;
  }

  @override
  Future<Server?> savedRecordingBackup(Server primary,
          {required String videoId}) async =>
      eligibleBackup;

  @override
  Future<Video?> fetchRecordingOnSavedBackup(Video original,
      {required Server primary,
      required Server target,
      required bool Function() isCurrent}) {
    expect(isKnownPublicRecording(original), isTrue);
    expect(primary.url, 'https://inv.example');
    expect(isCurrent(), isTrue);
    explicitAttempts.add(target);
    return explicitResponse.future;
  }
}

class DelayedDislikesService extends FakeService {
  final requested = Completer<void>();
  final responses = <Completer<Dislike>>[];

  @override
  Future<Dislike> getDislikes(String videoId) {
    final response = Completer<Dislike>();
    responses.add(response);
    if (!requested.isCompleted) requested.complete();
    return response.future;
  }
}

class RecordingPlayerCubit extends TestPlayerCubit {
  RecordingPlayerCubit(super.initialState, super.settings);

  final events = <MediaEvent>[];
  Iterable<MediaEvent> get errorEvents =>
      events.where((event) => event.state == MediaState.error);

  Future<void> waitForError() => errorEvents.isNotEmpty
      ? Future<void>.value()
      : stream
          .firstWhere((state) => state.mediaEvent.state == MediaState.error)
          .then((_) {});

  @override
  void setEvent(MediaEvent event) {
    events.add(event);
    emit(state.copyWith(mediaEvent: event));
  }
}

class TestVideoPlayerCubit extends VideoPlayerCubit {
  TestVideoPlayerCubit(super.initialState, super.player, super.settings);

  RecordingPlayerController? replacementController;
  final seekPositions = <Duration>[];
  final seekWaiters = <({int count, Completer<void> completer})>[];

  Future<void> waitForSeekCount(int count) {
    if (seekPositions.length >= count) return Future<void>.value();
    final waiter = Completer<void>();
    seekWaiters.add((count: count, completer: waiter));
    return waiter.future;
  }

  @override
  void onInit() {}

  @override
  void disposeControllers() {
    super.disposeControllers();
    videoController = replacementController;
    replacementController = null;
  }

  @override
  Future<void> seek(Duration position, {bool restorePlayIntent = true}) async {
    seekPositions.add(position);
    for (final waiter in List.of(seekWaiters)) {
      if (seekPositions.length >= waiter.count) {
        waiter.completer.complete();
        seekWaiters.remove(waiter);
      }
    }
  }
}

class RecordingPlayerController extends BetterPlayerController {
  RecordingPlayerController() : super(const BetterPlayerConfiguration());

  final sources = <BetterPlayerDataSource>[];
  final adaptiveTracks = <BetterPlayerAsmsTrack>[];
  @override
  List<BetterPlayerAsmsTrack> get betterPlayerAsmsTracks => adaptiveTracks;
  Iterable<String> get sourceUrls => sources.map((source) => source.url);
  @override
  BetterPlayerDataSource? get betterPlayerDataSource =>
      sources.isEmpty ? null : sources.last;
  final listeners = <Function(BetterPlayerEvent)>[];
  final failingUrls = <String>{};
  final heldUrls = <String, Completer<void>>{};
  final resolutionUrls = <String>[];
  final sourceWaiters = <String, List<Completer<void>>>{};
  final idleWaiters = <Completer<void>>[];
  var activeSetups = 0;
  var maxActiveSetups = 0;
  var pauseCalls = 0;
  var playing = false;
  var disposed = false;

  Completer<void> hold(String url) =>
      heldUrls.putIfAbsent(url, Completer<void>.new);

  Future<void> waitForSource(String url) {
    if (sources.any((source) => source.url == url)) return Future<void>.value();
    final waiter = Completer<void>();
    sourceWaiters.putIfAbsent(url, () => []).add(waiter);
    return waiter.future;
  }

  Future<void> waitForIdle() {
    if (activeSetups == 0) return Future<void>.value();
    final waiter = Completer<void>();
    idleWaiters.add(waiter);
    return waiter.future;
  }

  void dispatch(BetterPlayerEvent event) {
    for (final listener in List.of(listeners)) {
      listener(event);
    }
  }

  @override
  void addEventsListener(Function(BetterPlayerEvent) listener) {
    listeners.add(listener);
  }

  @override
  void removeEventsListener(Function(BetterPlayerEvent) listener) {
    listeners.remove(listener);
  }

  @override
  Future<void> setupDataSource(BetterPlayerDataSource source,
      {Duration? initialPosition,
      int? initialDashHeight,
      bool fastDashStartupFallback = false,
      bool Function()? canStartPlayback,
      BetterPlayerAsmsAudioTrack? Function(List<BetterPlayerAsmsAudioTrack>)?
          initialAudioTrackSelector}) async {
    if (disposed) throw StateError('Cannot set up a disposed controller');
    sources.add(source);
    for (final waiter in sourceWaiters.remove(source.url) ?? const []) {
      waiter.complete();
    }
    activeSetups++;
    if (activeSetups > maxActiveSetups) maxActiveSetups = activeSetups;
    try {
      final held = heldUrls[source.url];
      if (held != null) await held.future;
      if (!disposed) playing = true;
      if (failingUrls.contains(source.url)) {
        throw StateError('Rejected ${source.url}');
      }
    } finally {
      activeSetups--;
      if (activeSetups == 0) {
        for (final waiter in idleWaiters) {
          waiter.complete();
        }
        idleWaiters.clear();
      }
    }
  }

  @override
  Future<void> play() async {
    playing = true;
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    playing = false;
  }

  @override
  bool isPlaying() => playing;

  @override
  void setResolution(String url) {
    resolutionUrls.add(url);
  }

  @override
  void dispose({bool forceDispose = false}) {
    disposed = true;
    playing = false;
  }
}

FormatStream _stream(
  String url,
  String resolution, {
  String? itag,
  String quality = 'medium',
  String? qualityLabel,
  String size = '640x360',
}) =>
    FormatStream(url, itag ?? resolution, 'video/mp4', quality, 'mp4', 'h264',
        qualityLabel ?? resolution, resolution, size);

Video _videoWithFallback(
  String name, {
  String resolution = '360p',
  String? qualityLabel,
}) =>
    Video(
      videoId: '$name-video',
      dashUrl: 'https://inv.example/$name.mpd',
      formatStreams: [
        _stream('https://r1.googlevideo.com/$name.mp4', resolution,
            itag: '18', qualityLabel: qualityLabel),
      ],
    );

Future<void> _waitForDeferredFallback() {
  final done = Completer<void>();
  Timer.run(done.complete);
  return done.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMessageHandler(
    'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
    (message) async =>
        const StandardMessageCodec().encodeMessage(<Object?>[null]),
  );

  group('VideoCubit', () {
    setUp(() async {
      db = await SembastSqfDb.createInMemory();
      const server = Server(url: 'https://inv.example');
      await db.upsertServer(server);
      await db.useServer(server);
    });
    tearDown(() async {
      service = Service();
      await db.close();
    });

    group('activity instance routes', () {
      const recording = 'dQw4w9WgXcQ';
      const primary = Server(url: 'https://watch-a.example', id: 'watch-first');
      const firstBackup =
          Server(url: 'https://watch-b.example', id: 'watch-second');
      const secondBackup =
          Server(url: 'https://watch-c.example', id: 'watch-third');
      final requests = <Uri>[];
      final statuses = <String, int>{};
      final watchReplies = <String, String>{};
      final retryAfter = <String, String>{};
      final titles = <String, String>{};
      final listing = <String, bool>{};
      final upcoming = <String>{};
      final screens = <VideoCubit>[];
      late TestAppCubit app;
      late TestSettingsCubit settings;
      late TestPlayerCubit player;
      late DownloadManagerCubit downloads;
      late DateTime now;

      Iterable<Uri> getWatchRequests() =>
          requests.where((uri) => uri.path == '/api/v1/videos/$recording');

      Future<void> saveVideoRoute(
              {Server? first, List<Server> backups = const []}) =>
          InstanceActivityPreferences.save(
              db,
              InstanceActivity.video,
              InstanceActivityPreference(
                primaryChoice: first == null
                    ? null
                    : InstanceActivityPreferences.choiceId(first),
                backups:
                    backups.map(InstanceActivityPreferences.choiceId).toList(),
              ));

      Future<VideoState> open(
          {WatchVideoSelection? selection,
          bool prepareAutoplay = false}) async {
        final screen = VideoCubit(
            VideoState.init(videoId: recording), downloads, player, settings,
            selection: selection, prepareAutoplay: prepareAutoplay);
        screens.add(screen);
        if (!screen.state.loadingVideo) return screen.state;
        return screen.stream.firstWhere((state) => !state.loadingVideo);
      }

      setUp(() async {
        requests.clear();
        statuses.clear();
        watchReplies.clear();
        retryAfter.clear();
        titles.clear();
        listing.clear();
        upcoming.clear();
        screens.clear();
        now = DateTime.utc(2026, 12, 9);
        for (final account in [primary, firstBackup, secondBackup]) {
          await db.upsertServer(account);
        }
        service = Service(
            now: () => now,
            wait: (_) async {},
            httpClient: MockClient((request) async {
              requests.add(request.url);
              final path = request.url.path;
              final isSearch = path == '/api/v1/search';
              final isComments = path == '/api/v1/comments/$recording';
              final body = watchReplies[request.url.host];
              if (path == '/api/v1/videos/$recording' && body != null) {
                return http.Response(body, 200,
                    request: request,
                    headers: {'content-type': 'application/json'});
              }
              final status = isSearch ? 200 : statuses[request.url.host] ?? 200;
              final metadata = {
                'videoId': recording,
                'title': titles[request.url.host] ?? 'Public recording',
                if (listing[request.url.host] case final isListed?)
                  'isListed': isListed,
                if (upcoming.contains(request.url.host)) 'isUpcoming': true,
                if (isSearch) 'type': 'video',
              };
              return http.Response(
                  jsonEncode(status == 200
                      ? isSearch
                          ? [metadata]
                          : isComments
                              ? {'videoId': recording, 'comments': []}
                              : metadata
                      : {
                          'error': status == 404
                              ? 'Not found'
                              : 'Metadata request failed'
                        }),
                  status,
                  request: request,
                  headers: {
                    'content-type': 'application/json',
                    if (retryAfter[request.url.host] case final delay?)
                      'retry-after': delay,
                  });
            }));
        app = TestAppCubit(AppState(0, null, HomeLayout()));
        app.intentDataStreamSubscription =
            const Stream<void>.empty().listen((_) {});
        await app.stream.firstWhere((state) => state.server != null);
        settings = TestSettingsCubit(SettingsState.init(), app);
        await settings.setUseReturnYoutubeDislike(false);
        player = TestPlayerCubit(PlayerState(playQueue: ListQueue()), settings);
        downloads = DownloadManagerCubit(const DownloadManagerState(), player);
      });

      tearDown(() async {
        for (final screen in screens) {
          await screen.close();
        }
        await downloads.close();
        await player.close();
        await settings.close();
        await app.close();
        service.httpClient.close();
      });

      for (final (listed, restrictedTap) in [
        (true, false),
        (false, false),
        (true, true)
      ]) {
        test(
            'related tap keeps its account and visibility (listed $listed, restricted $restrictedTap)',
            () async {
          await saveVideoRoute(first: primary, backups: [secondBackup]);
          await settings.setDearrow(true);
          await settings.setPlayRecommendedNext(true);
          final started = Completer<void>();
          final release = Completer<void>();
          player.audioSession = await AudioSession.instance;
          service.httpClient.close();
          final branding = <Uri>[];
          service = Service(httpClient: MockClient((request) async {
            final url = request.url;
            if (url.host == 'sponsor.ajay.app') {
              branding.add(url);
              return http.Response(
                  '{"titles":[{"title":"Community title"}],"thumbnails":[]}',
                  200,
                  request: request);
            }
            if (url.path != '/api/v1/videos/$recording') {
              return http.Response('[]', 200, request: request);
            }
            requests.add(url);
            if (requests.length == 1) {
              started.complete();
              await release.future;
            }
            final display =
                url.queryParameters['fields']?.contains('description') != false;
            return http.Response(
                jsonEncode({
                  'videoId': recording,
                  'isListed': listed,
                  'title': 'Original title',
                  'lengthSeconds': 90,
                  'dashUrl':
                      '${firstBackup.url}/api/manifest/dash/id/$recording',
                  if (display) 'description': 'Now playing',
                  if (display)
                    'recommendedVideos': [
                      {'videoId': 'related0001', 'title': 'Next'}
                    ],
                }),
                200,
                request: request,
                headers: {'content-type': 'application/json'});
          }));
          final item = WatchVideoSelection.bind(
              Video(videoId: recording, isListed: restrictedTap ? false : null),
              firstBackup);
          player.noteWatchSelection(recording);
          final launch = player.playVideo([item], audio: false);
          await started.future.timeout(const Duration(seconds: 3));
          const manual = Video(videoId: 'manual00001');
          if (listed) player.queueVideos([manual]);
          release.complete();
          await launch;
          expect(player.state.mediaCommand, isNotNull);
          expect(branding, isEmpty);
          expect(requests.single.origin, firstBackup.url);
          final initial = player.state.currentlyPlaying!;
          if (restrictedTap) {
            expect(initial.isListed, isFalse);
            expect(initial.title, 'Original title');
            expect(initial.description, 'Now playing');
            expect(player.state.playQueue, [manual.videoId]);
            return;
          }
          expect(
              requests.single.queryParameters['fields'], contains('dashUrl'));
          expect(initial.title, 'Original title');
          expect(initial.recommendedVideos, isEmpty);
          final updated = player.stream.firstWhere(
              (state) => state.currentlyPlaying?.description == 'Now playing');
          player.setEvent(MediaEvent(
              state: MediaState.playing,
              type: MediaEventType.playbackSample,
              value: const Duration(seconds: 1)));
          final current = (await updated.timeout(const Duration(seconds: 3)))
              .currentlyPlaying!;
          expect(current.playbackSourceId, same(initial.playbackSourceId));
          expect(requests.map((u) => u.origin),
              [firstBackup.url, firstBackup.url]);
          expect(branding, hasLength(listed ? 1 : 0));
          expect(current.title, listed ? 'Community title' : 'Original title');
          expect(current.recommendedVideos.single.watchSource?.accountId,
              firstBackup.accountId);
          expect(player.state.playQueue, [if (listed) manual.videoId]);
        });
      }

      for (final scenario in [
        'timestamp',
        'retired session',
        'cached title',
        'backup'
      ]) {
        test('direct Watch defers branding until decoder progress ($scenario)',
            () async {
          final timestamp = scenario == 'timestamp';
          final retire = scenario == 'retired session';
          final cached = scenario == 'cached title';
          if (scenario == 'backup') {
            await saveVideoRoute(backups: [firstBackup]);
          }
          await settings.setDearrow(true);
          await settings.setDearrowThumbnails(true);
          if (cached) {
            await db
                .upsertDeArrowCache(DeArrowCache(recording)..title = 'Cached');
          }
          await settings.setPlayRecommendedNext(true);
          player.audioSession = await AudioSession.instance;
          service.httpClient.close();
          final branding = Completer<void>();
          final thumbnailChecks = <Uri>[];
          final release = Completer<void>();
          final api =
              _PendingLoginService(httpClient: MockClient((request) async {
            final url = request.url;
            if (url.host == 'sponsor.ajay.app') {
              branding.complete();
              await release.future;
              return http.Response(
                  '{"titles":[{"title":"Community title"}],"thumbnails":[{"timestamp":10}]}',
                  200,
                  request: request);
            }
            if (url.host == 'dearrow-thumb.ajay.app') {
              thumbnailChecks.add(url);
              return http.Response('', 200, request: request);
            }
            if (url.path != '/api/v1/videos/$recording') {
              return http.Response('[]', 200, request: request);
            }
            requests.add(url);
            return http.Response(
                jsonEncode({
                  'videoId': recording,
                  'isListed': true,
                  'title': 'Original title',
                  'lengthSeconds': 90,
                  'dashUrl':
                      'https://inv.example/api/manifest/dash/id/$recording',
                  'description': 'Now playing',
                  'recommendedVideos': [
                    {'videoId': 'related0001', 'title': 'Next'},
                    {
                      'videoId': 'hidden00001',
                      'title': Video.privatePlaceholderTitle
                    },
                  ],
                }),
                200,
                request: request,
                headers: {'content-type': 'application/json'});
          }));
          service = api;
          addTearDown(() {
            if (!release.isCompleted) release.complete();
            if (!api.login.isCompleted) api.login.complete(false);
          });
          final start = timestamp ? const Duration(seconds: 12) : null;
          final screen = VideoCubit(
              VideoState.init(videoId: recording), downloads, player, settings,
              startAt: start, prepareAutoplay: true);
          screens.add(screen);
          await Future.any([branding.future, api.checking.future])
              .timeout(const Duration(seconds: 3));
          await pumpEventQueue();
          expect(branding.isCompleted, isFalse);
          expect(screen.state.loadingVideo, isFalse);
          expect(requests.single.queryParameters['fields'], isNull);
          final original = screen.state.video!;
          if (scenario == 'backup') {
            expect(original.playbackConnection?.activityRoute, isNotNull);
          }
          expect(original.recommendedVideos.single.title, 'Next');
          expect(
              await screen.startWatchAutoplay(
                  isCurrent: () => true, selectedByUser: true),
              isTrue);
          expect(player.state.mediaCommand, isNotNull);
          if (timestamp) expect(player.state.startAt, start);
          expect(player.state.currentlyPlaying?.title,
              cached ? 'Cached' : 'Original title');
          expect(branding.isCompleted, isFalse);
          api.login.complete(true);
          player.setEvent(const MediaEvent(
              state: MediaState.playing,
              type: MediaEventType.playbackSample,
              value: Duration(seconds: 13)));
          await branding.future.timeout(const Duration(seconds: 3));
          if (retire) api.clearSessionCaches();
          release.complete();
          await pumpEventQueue();
          final current = player.state.currentlyPlaying!;
          expect(current.title, retire ? 'Original title' : 'Community title');
          expect(thumbnailChecks, hasLength(retire ? 0 : 1));
          expect(current.deArrowThumbnailUrl,
              retire ? isNull : thumbnailChecks.single.toString());
          expect(current.description, 'Now playing');
          expect(current.playbackSourceId, same(original.playbackSourceId));
          expect(current.recommendedVideos.single.title, 'Next');
          expect(player.state.playQueue, ['related0001']);
          expect(screen.state.isLoggedIn, isTrue);
          expect(requests, hasLength(1));
        });
      }

      for (final (listed, cached, route) in [
        (false, true, 'autoplay'),
        (true, true, 'autoplay'),
        (true, false, 'manual'),
        for (final cached in [true, false])
          for (final route in ['autoplay', 'manual', 'primary', 'backup'])
            (null, cached, route)
      ]) {
        test(
            'direct Watch branding requires a listed recording ($listed, cached $cached, $route)',
            () async {
          await settings.setDearrow(true);
          if (route == 'primary') await saveVideoRoute(first: primary);
          if (route == 'backup') await saveVideoRoute(backups: [firstBackup]);
          if (cached) {
            await db
                .upsertDeArrowCache(DeArrowCache(recording)..title = 'Cached');
          }
          service.httpClient.close();
          service = Service(httpClient: MockClient((request) async {
            requests.add(request.url);
            if (request.url.host == 'sponsor.ajay.app') {
              return http.Response(
                  '{"titles":[{"title":"Community title"}],"thumbnails":[]}',
                  200,
                  request: request);
            }
            return http.Response(
                jsonEncode({
                  'videoId': recording,
                  if (listed != null) 'isListed': listed,
                  'title': 'Original',
                  'lengthSeconds': 90,
                  'dashUrl':
                      '${request.url.origin}/api/manifest/dash/id/$recording',
                }),
                200,
                request: request);
          }));
          final loaded = await open(prepareAutoplay: route != 'manual');
          final expected = cached ? 'Cached' : 'Community title';
          expect(loaded.video?.title, listed == true ? expected : 'Original');
          expect(
              loaded.video?.watchSource, listed == true ? isNull : isNotNull);
          await screens.single.showDeferredDetails();
          final refresh = listed == null && route == 'autoplay';
          if (refresh) {
            player.audioSession = await AudioSession.instance;
            expect(
                await screens.single.startWatchAutoplay(
                    isCurrent: () => true, selectedByUser: true),
                isTrue);
            expect(player.state.currentlyPlaying?.title, 'Original');
          }
          expect(requests.map((url) => url.host), [
            route == 'primary' ? 'watch-a.example' : 'inv.example',
            if (refresh) 'inv.example',
            if (listed == true && !cached) 'sponsor.ajay.app'
          ]);
        });
      }

      test('search stays on current and a Watch tap uses the ordered choices',
          () async {
        await saveVideoRoute(
            first: primary, backups: [firstBackup, secondBackup]);
        statuses['watch-a.example'] = 503;
        statuses['watch-b.example'] = 503;
        final search = await service.search('public recording');
        final result = search.videos.single;
        expect(result.canRoutePublicly, isTrue);

        final state =
            await open(selection: WatchVideoSelection.fromVideo(result));
        expect(state.error, isEmpty);
        expect(state.video?.playbackConnection?.server.accountId,
            secondBackup.accountId);
        expect(state.video?.canRoutePublicly, isTrue);
        final hosts = requests
            .where((uri) =>
                uri.path == '/api/v1/search' ||
                uri.path == '/api/v1/videos/$recording')
            .map((uri) => uri.host)
            .toList();
        expect(hosts, [
          'inv.example',
          'watch-a.example',
          'watch-a.example',
          'watch-b.example',
          'watch-c.example',
        ]);
        expect(
            (await db.getCurrentlySelectedServer()).url, 'https://inv.example');
      });

      const eu = Server(url: 'https://eu.yt.chocolatemoo53.com', id: 'eu');
      const usOrigin = 'https://yt.chocolatemoo53.com';
      const usHome = '$usOrigin/';
      for (final (status, location, listed, saved, cooldown) in [
        (301, usHome, true, true, false),
        (301, usOrigin, true, true, false),
        (301, usHome, false, true, false),
        (301, usHome, true, false, false),
        (301, usHome, true, true, true),
        (302, usHome, true, true, false),
        (301, '${usHome}login', true, true, false),
        (301, '$usHome?reason=access', true, true, false),
        (301, 'https://other.example/', true, true, false),
      ]) {
        test(
            'ChocolateMoo EU Watch redirect $status $location '
            '(listed $listed, saved $saved, cooldown $cooldown)', () async {
          await db.upsertServer(eu);
          await saveVideoRoute(first: eu, backups: [if (saved) firstBackup]);
          service.httpClient.close();
          service = Service(httpClient: MockClient((request) async {
            requests.add(request.url);
            if (request.url.host == 'eu.yt.chocolatemoo53.com') {
              return http.Response('', status, request: request, headers: {
                'location': location,
                if (cooldown) 'retry-after': '120',
              });
            }
            return http.Response(
                jsonEncode({
                  'videoId': recording,
                  'title': 'Recording',
                  'isListed': true,
                  'formatStreams': [
                    _stream('${firstBackup.url}/watch.mp4', '360p', itag: '18')
                  ],
                }),
                200,
                request: request,
                headers: {'content-type': 'application/json'});
          }));
          final state = await open(
              prepareAutoplay: location != usHome || cooldown,
              selection: WatchVideoSelection.fromVideo(
                  Video(videoId: recording, isListed: listed)));
          final allowed = status == 301 &&
              (location == usHome || location == usOrigin) &&
              listed &&
              saved &&
              !cooldown;
          expect(requests.map((r) => r.host),
              isNot(contains(Uri.parse(location).host)));
          expect(getWatchRequests().map((r) => r.host),
              ['eu.yt.chocolatemoo53.com', if (allowed) 'watch-b.example']);
          expect(state.error.isEmpty, allowed);
          if (allowed) {
            expect(state.video?.playbackConnection?.server.accountId,
                firstBackup.accountId);
          }
          expect((await db.getCurrentlySelectedServer()).url,
              'https://inv.example');
        });
      }

      test('Watch advances past metadata 500 and 408 failures', () async {
        await saveVideoRoute(
            first: primary, backups: [firstBackup, secondBackup]);
        statuses['watch-a.example'] = 500;
        statuses['watch-b.example'] = 408;

        final state = await open(
            selection: WatchVideoSelection.fromVideo(
                const Video(videoId: recording, isListed: true)));

        expect(state.error, isEmpty);
        expect(state.video?.playbackConnection?.server.accountId,
            secondBackup.accountId);
        expect(getWatchRequests().map((uri) => uri.host), [
          'watch-a.example',
          'watch-a.example',
          'watch-b.example',
          'watch-c.example',
        ]);
      });

      for (final broken in [
        '{"videoId":"$recording","isListed":true,"adaptiveFormats":[]}',
        '{"videoId":"ABCDEFGHIJK","isListed":true}',
        '{',
      ]) {
        test('Watch autoplay skips unusable backup after 503 ($broken)',
            () async {
          await saveVideoRoute(
              first: primary, backups: [firstBackup, secondBackup]);
          statuses['watch-a.example'] = 503;
          watchReplies['watch-b.example'] = broken;
          watchReplies['watch-c.example'] = jsonEncode({
            'videoId': recording,
            'isListed': true,
            'hlsUrl': '${secondBackup.url}/playlist/index.m3u8',
          });

          final state = await open(
              prepareAutoplay: true,
              selection: WatchVideoSelection.fromVideo(
                  const Video(videoId: recording, isListed: true)));

          expect(getWatchRequests().map((uri) => uri.host), [
            'watch-a.example',
            'watch-b.example',
            'watch-c.example',
          ]);
          expect(state.error, isEmpty);
          expect(state.video?.playbackConnection?.server.accountId,
              secondBackup.accountId);
        });
      }

      test('Watch continues when the first backup reports an upcoming video',
          () async {
        await saveVideoRoute(
            first: primary, backups: [firstBackup, secondBackup]);
        statuses['watch-a.example'] = 503;
        upcoming.add('watch-b.example');

        final state = await open(
            selection: WatchVideoSelection.fromVideo(
                const Video(videoId: recording, isListed: true)));

        expect(getWatchRequests().map((uri) => uri.host), [
          'watch-a.example',
          'watch-a.example',
          'watch-b.example',
          'watch-c.example',
        ]);
        expect(state.error, isEmpty);
        expect(state.video?.playbackConnection?.server.accountId,
            secondBackup.accountId);
      });

      test('Watch skips a 503 backup until its Retry-After expires', () async {
        await saveVideoRoute(
            first: primary, backups: [firstBackup, secondBackup]);
        statuses['watch-a.example'] = 503;
        statuses['watch-b.example'] = 503;
        retryAfter['watch-b.example'] = '60';
        final selection = WatchVideoSelection.fromVideo(
            const Video(videoId: recording, isListed: true));

        expect((await open(selection: selection)).error, isNotEmpty);
        expect(
            getWatchRequests().map((uri) => uri.host).last, 'watch-b.example');

        requests.clear();
        statuses.remove('watch-b.example');
        retryAfter.clear();
        final duringCooldown = await open(selection: selection);
        expect(getWatchRequests().map((uri) => uri.host), [
          'watch-a.example',
          'watch-a.example',
          'watch-c.example',
        ]);
        expect(duringCooldown.video?.playbackConnection?.server.accountId,
            secondBackup.accountId);

        now = now.add(const Duration(seconds: 61));
        requests.clear();
        final afterCooldown = await open(selection: selection);
        expect(
            getWatchRequests().map((uri) => uri.host).last, 'watch-b.example');
        expect(afterCooldown.video?.playbackConnection?.server.accountId,
            firstBackup.accountId);
      });

      for (final ranked in [false, true]) {
        test(
            'Watch retains its last attempt when a backup cools while '
            'preparing (ranked=$ranked)', () async {
          final api = _PreparationGateService(
              now: () => now,
              wait: (_) async {},
              httpClient: service.httpClient);
          service = api;
          await InstanceActivityPreferences.save(
              db,
              InstanceActivity.video,
              InstanceActivityPreference(
                  primaryChoice: InstanceActivityPreferences.choiceId(primary),
                  backups: ranked
                      ? [InstanceActivityPreferences.bestSaved]
                      : [firstBackup, secondBackup]
                          .map(InstanceActivityPreferences.choiceId)));
          api.backendHealth.recordInstanceStartupFailure(
              await db.getCurrentlySelectedServer());
          final route = await ActivityInstanceRoute.resolve(
              db, InstanceActivity.video,
              publicContent: true,
              recentlyFailed:
                  api.backendHealth.hasRecentInstanceStartupFailure);
          listing[Uri.parse(primary.url).host] = true;
          final original = await api.getActivityVideo(recording, route);
          for (var used = 0; used < 4; used++) {
            expect(route.reserveAttempt(), isTrue);
          }
          final other = await ActivityInstanceRoute.resolve(
              db, InstanceActivity.music,
              publicContent: false, originatingAccount: firstBackup);
          requests.clear();
          api.onPreparing = (account) async {
            expect(account?.accountId, firstBackup.accountId);
            api.onPreparing = null;
            final host = Uri.parse(firstBackup.url).host;
            statuses[host] = 503;
            retryAfter[host] = '60';
            await expectLater(
                api.getActivityVideo(recording, other),
                throwsA(isA<InvidiousServiceError>()
                    .having((error) => error.statusCode, 'status', 503)));
          };

          final recovered = await api.fetchPlaybackInstanceFallback(original,
              isCurrent: () => true);

          expect(recovered?.playbackConnection?.server.accountId,
              secondBackup.accountId);
          expect(route.hasAttempt, isFalse);
          expect(getWatchRequests().map((uri) => uri.host), [
            Uri.parse(firstBackup.url).host,
            Uri.parse(secondBackup.url).host
          ]);
        });
      }

      test('a public Watch 404 offers the named video backup for one tap',
          () async {
        await saveVideoRoute(
            first: primary, backups: [firstBackup, secondBackup]);
        statuses['watch-a.example'] = 404;
        final failed = await open(
            selection: WatchVideoSelection.fromVideo(
                const Video(videoId: recording, isListed: true)));
        expect(failed.recordingFailure?.instance?.accountId, primary.accountId);
        expect(
            failed.recordingFailure?.backup?.accountId, firstBackup.accountId);
        expect(getWatchRequests().map((uri) => uri.host), ['watch-a.example']);

        final screen = screens.single;
        final opened = screen.tryRecordingBackup();
        await screen.tryRecordingBackup();
        await opened;
        expect(screen.state.error, isEmpty);
        expect(screen.state.video?.playbackConnection?.server.accountId,
            firstBackup.accountId);
        expect(getWatchRequests().map((uri) => uri.host),
            ['watch-a.example', 'watch-b.example']);
        expect(
            (await db.getCurrentlySelectedServer()).url, 'https://inv.example');
      });

      test('public Watch HTTP 500 can open a saved instance for one playback',
          () async {
        await saveVideoRoute(first: primary);
        statuses['watch-a.example'] = 500;
        final selection = WatchVideoSelection.fromVideo(
            const Video(videoId: recording, isListed: true));
        final failed = (await open(selection: selection)).recordingFailure!;
        final screen = screens.single;
        expect(failed.cause, isA<InvidiousServiceError>());
        expect((failed.cause as InvidiousServiceError).statusCode, 500);
        expect(getWatchRequests().map((uri) => uri.host),
            ['watch-a.example', 'watch-a.example']);
        final choices = await screen.playbackInstanceChoices(failed);
        final alternate = choices.singleWhere(
            (account) => account.accountId == secondBackup.accountId);

        requests.clear();
        await screen.selectPlaybackInstance(alternate, failed);

        final connection = screen.state.video!.playbackConnection!;
        expect(screen.state.error, isEmpty);
        expect(connection.server.accountId, alternate.accountId);
        expect(connection.activityRoute?.isPlaybackChoice, isTrue);
        expect(connection.takeInitialPlaybackHandoff(), isTrue);
        expect(connection.takeInitialPlaybackHandoff(), isFalse);
        expect(getWatchRequests().map((uri) => uri.host), ['watch-c.example']);
        expect(
            (await db.getCurrentlySelectedServer()).url, 'https://inv.example');
        expect(
            InstanceActivityPreferences.preference(db, InstanceActivity.video)
                .primaryChoice,
            InstanceActivityPreferences.choiceId(primary));
        await expectLater(
            screen.selectPlaybackInstance(alternate, failed), throwsStateError);

        requests.clear();
        await screen.onReady();
        expect(getWatchRequests().map((uri) => uri.host),
            ['watch-a.example', 'watch-a.example']);
      });

      test('public Watch can choose another host while its origin cools down',
          () async {
        await saveVideoRoute(first: primary);
        statuses['watch-a.example'] = 503;
        retryAfter['watch-a.example'] = '60';
        final failed = (await open(
                selection: WatchVideoSelection.fromVideo(
                    const Video(videoId: recording, isListed: true))))
            .recordingFailure!;
        final screen = screens.single;
        expect(failed.retryAt, isNotNull);
        expect(screen.canChoosePlaybackInstance(failed), isTrue);
        final choices = await screen.playbackInstanceChoices(failed);
        expect(
            choices.map((choice) => choice.url), isNot(contains(primary.url)));

        requests.clear();
        await expectLater(
            screen.selectPlaybackInstance(primary, failed), throwsStateError);
        await screen.selectPlaybackInstance(
            choices.singleWhere(
                (account) => account.accountId == firstBackup.accountId),
            failed);
        expect(screen.state.error, isEmpty);
        expect(getWatchRequests().map((uri) => uri.host), ['watch-b.example']);
      });

      test('a failed temporary choice keeps Watch cooldowns by origin',
          () async {
        await saveVideoRoute(first: primary);
        final alias =
            firstBackup.copyWith(id: 'watch-b-alias', name: 'B alias');
        await db.upsertServer(alias);
        statuses['watch-a.example'] = 503;
        retryAfter['watch-a.example'] = '60';
        statuses['watch-b.example'] = 503;
        retryAfter['watch-b.example'] = '30';
        final failed = (await open(
                selection: WatchVideoSelection.fromVideo(
                    const Video(videoId: recording, isListed: true))))
            .recordingFailure!;
        final screen = screens.single;
        expect(failed.retryAt, isNotNull);
        expect(await screen.playbackInstanceChoices(failed), contains(alias));

        requests.clear();
        await screen.selectPlaybackInstance(firstBackup, failed);

        final nextFailure = screen.state.recordingFailure!;
        expect(nextFailure.instance?.accountId, firstBackup.accountId);
        expect(nextFailure.retryAt, isNotNull);
        final hosts = (await screen.playbackInstanceChoices(nextFailure))
            .map((choice) => Uri.parse(choice.url).host);
        expect(hosts, isNot(contains('watch-a.example')));
        expect(hosts, isNot(contains('watch-b.example')));
        expect(hosts, contains('watch-c.example'));
        await screen.onReady();
        expect(screen.state.recordingFailure, same(nextFailure));
        expect(getWatchRequests().map((uri) => uri.host), ['watch-b.example']);
      });

      testWidgets('Watch Retry follows a saved primary on a different origin',
          (tester) async {
        const alias = Server(
            id: 'watch-a-alias', url: 'https://watch-a.example:443/mirror');
        final failed = (await tester.runAsync(() async {
          await db.upsertServer(alias);
          await saveVideoRoute(first: primary);
          statuses['watch-a.example'] = 503;
          retryAfter['watch-a.example'] = '60';
          return open(
              selection: WatchVideoSelection.fromVideo(
                  const Video(videoId: recording, isListed: true)));
        }))!;
        final screen = screens.single;
        await tester.pumpWidget(MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: WatchRecordingFailureView(cubit: screen, state: failed),
          ),
        ));
        TextButton retry() => tester.widget<TextButton>(find.ancestor(
            of: find.text('Retry'),
            matching:
                find.byWidgetPredicate((widget) => widget is TextButton)));
        expect(retry().onPressed, isNull);
        requests.clear();

        await tester.runAsync(() async {
          await saveVideoRoute(first: alias);
          await screen.onReady();
        });
        await tester.pump();
        expect(retry().onPressed, isNull);
        expect(screen.state.recordingFailure, same(failed.recordingFailure));
        expect(getWatchRequests(), isEmpty);

        await tester.runAsync(() async {
          statuses['watch-b.example'] = 503;
          retryAfter['watch-b.example'] = '15';
          final route = ActivityInstanceRoute.forPlaybackChoice(
              db, InstanceActivity.video, firstBackup);
          await expectLater(service.getActivityVideo(recording, route),
              throwsA(isA<InvidiousServiceError>()));
          statuses.remove('watch-b.example');
          retryAfter.remove('watch-b.example');
          requests.clear();
          await saveVideoRoute(first: firstBackup);
          await screen.onReady();
        });
        await tester.pump();
        expect(retry().onPressed, isNull);
        expect(getWatchRequests(), isEmpty);

        now = now.add(const Duration(seconds: 16));
        await tester.pump(const Duration(seconds: 16));
        expect(retry().onPressed, isNotNull);
        await tester.runAsync(() async {
          final loaded =
              screen.stream.firstWhere((state) => !state.loadingVideo);
          await tester.tap(find.text('Retry'));
          await loaded;
        });
        expect(getWatchRequests().map((uri) => uri.host), ['watch-b.example']);
        expect(screen.state.video?.playbackConnection?.server.accountId,
            firstBackup.accountId);
        await tester.pumpWidget(const SizedBox.shrink());
      });

      test('public Watch Retry follows a selected instance after a cooldown',
          () async {
        await db.useServer(primary);
        await saveVideoRoute();
        statuses['watch-a.example'] = 503;
        retryAfter['watch-a.example'] = '60';
        final failed = await open(
            selection: WatchVideoSelection.fromVideo(
                const Video(videoId: recording, isListed: true)));
        expect(failed.recordingFailure?.retryAt, isNotNull);
        requests.clear();

        await db.useServer(firstBackup);
        await screens.single.onReady();
        expect(getWatchRequests().map((uri) => uri.host), ['watch-b.example']);
        expect(screens.single.state.error, isEmpty);
      });

      for (final (label, selection) in [
        ('unverified link', null),
        (
          'source-bound recording',
          WatchVideoSelection.fromVideo(const Video(videoId: recording),
              originatingAccount: primary)
        ),
      ]) {
        test('a cooldown keeps Retry disabled for a $label', () async {
          await saveVideoRoute(first: primary);
          statuses['watch-a.example'] = 503;
          retryAfter['watch-a.example'] = '60';
          final failed = (await open(selection: selection)).recordingFailure!;
          expect(failed.retryAt, isNotNull);
          requests.clear();

          await saveVideoRoute(first: firstBackup);
          final screen = screens.single;
          expect(screen.recordingRetryDelay(failed, firstBackup), isNotNull);
          await screen.onReady();
          expect(screen.state.recordingFailure, same(failed));
          expect(getWatchRequests(), isEmpty);
        });
      }

      test('a failed bare Watch link cannot send its ID to another instance',
          () async {
        await saveVideoRoute(first: primary);
        statuses['watch-a.example'] = 500;
        final failed = (await open()).recordingFailure!;
        final screen = screens.single;
        expect(screen.canChoosePlaybackInstance(failed), isFalse);
        expect(await screen.playbackInstanceChoices(failed), isEmpty);

        requests.clear();
        await expectLater(screen.selectPlaybackInstance(firstBackup, failed),
            throwsStateError);
        expect(getWatchRequests(), isEmpty);
      });

      test('dynamic choices follow current on the next public Watch tap',
          () async {
        await saveVideoRoute();
        await db.useServer(firstBackup);
        final state = await open(
            selection: WatchVideoSelection.fromVideo(
                const Video(videoId: recording, isListed: true)));
        expect(state.error, isEmpty);
        expect(getWatchRequests().map((uri) => uri.host), ['watch-b.example']);
      });

      test('reopening the same video on a new first choice starts a new source',
          () async {
        final selection = WatchVideoSelection.fromVideo(
            const Video(videoId: recording, isListed: true));
        final original = (await open(selection: selection)).video!;
        await saveVideoRoute(first: primary);
        final reopened = (await open(selection: selection)).video!;
        final screen = screens.last;

        expect(original.playbackConnection?.server.url, 'https://inv.example');
        expect(reopened.playbackConnection?.server.url, primary.url);
        expect(screens.first.canRestartVideo(original), isFalse);
        expect(screen.canRestartVideo(original), isFalse);
        expect(screen.canRestartVideo(reopened), isTrue);
      });

      for (final change in [
        'current instance',
        'Video primary',
        'Use current'
      ]) {
        test('Retry on an open public Watch failure follows a changed $change',
            () async {
          await db.useServer(change == 'Use current' ? firstBackup : primary);
          if (change != 'current instance') {
            await saveVideoRoute(first: primary);
          }
          statuses['watch-a.example'] = 500;
          final failed = await open(
              selection: WatchVideoSelection.fromVideo(
                  const Video(videoId: recording, isListed: true)));
          expect(
              failed.recordingFailure?.instance?.accountId, primary.accountId);
          expect(getWatchRequests().map((uri) => uri.host),
              ['watch-a.example', 'watch-a.example']);
          requests.clear();

          if (change == 'current instance') {
            await db.useServer(firstBackup);
          } else {
            await saveVideoRoute(
                first: change == 'Use current' ? null : firstBackup);
          }
          final screen = screens.single;
          await screen.onReady();
          expect(
              getWatchRequests().map((uri) => uri.host), ['watch-b.example']);
          expect(screen.state.error, isEmpty);
          expect(screen.state.video?.playbackConnection?.server.accountId,
              firstBackup.accountId);
        });
      }

      test('a private placeholder on a public card keeps Retry on its origin',
          () async {
        await saveVideoRoute(first: primary);
        titles['watch-a.example'] = Video.privatePlaceholderTitle;
        final failed = await open(
            selection: WatchVideoSelection.fromVideo(
                const Video(videoId: recording, isListed: true)));
        expect(
            failed.recordingFailure?.cause, isA<PrivateRecordingPlaceholder>());
        await saveVideoRoute(first: firstBackup);
        requests.clear();
        await screens.single.onReady();
        expect(getWatchRequests().map((uri) => uri.host), ['watch-a.example']);
        expect(screens.single.state.recordingFailure?.cause,
            isA<PrivateRecordingPlaceholder>());
      });

      test('a direct Watch link tries its configured first choice only',
          () async {
        await saveVideoRoute(first: primary, backups: [firstBackup]);
        statuses['watch-a.example'] = 503;
        final bare = await open();
        expect(bare.error, contains('503'));
        expect(bare.recordingFailure?.instance?.accountId, primary.accountId);
        expect(bare.recordingFailure?.backup, isNull);
        expect(getWatchRequests().map((uri) => uri.host),
            ['watch-a.example', 'watch-a.example']);

        await saveVideoRoute(first: firstBackup, backups: [secondBackup]);
        requests.clear();
        await screens.single.onReady();
        final loaded = screens.single.state;
        expect(loaded.error, isEmpty);
        expect(loaded.video?.playbackConnection?.server.accountId,
            firstBackup.accountId);
        expect(loaded.video?.watchSource?.accountId, firstBackup.accountId);
        expect(getWatchRequests().map((uri) => uri.host), ['watch-b.example']);
      });

      for (final (label, first) in [
        ('an explicit first choice', primary),
        ('Use current', null),
      ]) {
        test('a listed direct Watch link can use a backup with $label',
            () async {
          if (first == null) await db.useServer(primary);
          await saveVideoRoute(first: first, backups: [firstBackup]);
          listing['watch-a.example'] = true;
          final selected = await db.getCurrentlySelectedServer();

          final video = (await open()).video!;
          expect(video.canRoutePublicly, isTrue);
          expect(video.playbackConnection?.server.accountId, primary.accountId);
          expect(
              getWatchRequests().map((uri) => uri.host), ['watch-a.example']);

          final fallback = await service.fetchPlaybackInstanceFallback(video,
              isCurrent: () => true);

          expect(fallback?.playbackConnection?.server.accountId,
              firstBackup.accountId);
          expect(getWatchRequests().map((uri) => uri.host),
              ['watch-a.example', 'watch-b.example']);
          expect((await db.getCurrentlySelectedServer()).url, selected.url);
        });
      }

      test('an unlisted direct Watch link cannot use a playback backup',
          () async {
        await saveVideoRoute(first: primary, backups: [firstBackup]);
        listing['watch-a.example'] = false;

        final video = (await open()).video!;
        expect(video.watchSource?.accountId, primary.accountId);
        expect(video.playbackConnection?.activityRoute?.hasBackups, isFalse);
        expect(
            await service.fetchPlaybackInstanceFallback(video,
                isCurrent: () => true),
            isNull);
        expect(getWatchRequests().map((uri) => uri.host), ['watch-a.example']);
      });

      test(
          'a direct Watch link defaults to the current instance without a '
          'first choice', () async {
        await saveVideoRoute(backups: [firstBackup]);
        statuses['inv.example'] = 503;
        final bare = await open();
        expect(bare.error, contains('503'));
        expect(bare.recordingFailure?.backup, isNull);
        expect(getWatchRequests().map((uri) => uri.host),
            ['inv.example', 'inv.example']);

        await db.useServer(firstBackup);
        requests.clear();
        await screens.single.onReady();
        expect(getWatchRequests(), isEmpty);
        expect(screens.single.state.recordingFailure?.instance?.url,
            'https://inv.example');
      });

      test('source-bound Watch stays with its original instance', () async {
        await saveVideoRoute(first: primary, backups: [firstBackup]);
        statuses['watch-c.example'] = 503;
        final bound = await open(
            selection: WatchVideoSelection.fromVideo(WatchVideoSelection.bind(
                const Video(videoId: recording, isListed: true),
                secondBackup)));
        expect(bound.error, contains('503'));
        expect(getWatchRequests().map((uri) => uri.host),
            ['watch-c.example', 'watch-c.example']);
      });

      test('a saved copy on the pinned Watch primary can load before metadata',
          () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await saveVideoRoute(first: firstBackup);
        statuses['watch-b.example'] = 503;
        final audio = AdaptiveFormat(
            null,
            '128000',
            null,
            '${firstBackup.url}/videoplayback?itag=251&sig=audio',
            '251',
            'audio/webm; codecs="opus"',
            '12345',
            '1700000000000',
            'RECTANGULAR',
            'webm',
            'opus',
            null,
            null);
        final rendition = AdaptiveFormat(
            null,
            '1000000',
            null,
            '${firstBackup.url}/videoplayback?itag=248&sig=video',
            '248',
            'video/webm; codecs="vp9"',
            '54321',
            '1700000000000',
            'RECTANGULAR',
            'webm',
            'vp9',
            '1080p',
            '1080');
        final proof = DownloadPlaybackProvenance.create(
            video:
                Video(videoId: recording, adaptiveFormats: [audio, rendition]),
            server: firstBackup,
            audioOnly: false,
            container: DownloadContainer.webm,
            audio: audio,
            videoFormat: rendition,
            byteLength: 32100,
            sha256: 'a' * 64)!;
        const folder = 'content://documents/tree/primary%3AVidere';
        await db.upsertDownload(DownloadedVideo(
            videoId: recording,
            title: 'Saved recording',
            profileId: firstBackup.profileId,
            accountId: firstBackup.accountId,
            lengthSeconds: 60,
            quality: '1080p',
            downloadComplete: true,
            container: DownloadContainer.webm,
            playbackProvenance: proof,
            storageUri: '$folder/document/primary%3AVidere%2Fvideo.webm',
            folderUri: folder));

        final state = await open(
            selection: WatchVideoSelection.fromVideo(
                const Video(videoId: recording, isListed: true)));
        final route = state.video?.playbackConnection;
        expect(state.video?.downloadPlaybackOnly, isTrue);
        expect(state.video?.title, 'Saved recording');
        expect(route?.server.accountId, firstBackup.accountId);
        expect(route?.activityRoute?.activity, InstanceActivity.video);
        expect(route?.isAdmitted(db), isTrue);
        expect(route?.takeInitialPlaybackHandoff(), isTrue);
        expect(
            (await db.getCurrentlySelectedServer()).url, 'https://inv.example');
      });

      test(
          'queue restoration preserves exact account and rejects endpoint edit',
          () async {
        const account = Server(
            url: 'https://watch-c.example',
            id: 'watch-third',
            sidCookie: 'fixture-secret');
        await db.upsertServer(account);
        final video = WatchVideoSelection.bind(
            const Video(videoId: recording, isListed: true), account);
        final saved =
            PlaybackSession(videos: [video], currentId: recording, seconds: 12)
                .encode();
        expect(saved, isNot(contains('fixture-secret')));
        expect(saved, isNot(contains(account.url)));
        final restored = PlaybackSession.decode(saved)!.videos.single;
        expect(restored.watchSource?.resolve(db)?.accountId, account.id);
        expect(restored.canRoutePublicly, isFalse);
        expect(
            Video.fromJson({...video.toJson(), 'watchSource': []}).watchSource,
            isNull);

        await db.upsertServer(account.copyWith(url: 'https://changed.example'));
        final failed =
            await open(selection: WatchVideoSelection.fromVideo(restored));
        expect(failed.video, isNull);
        expect(failed.error, coulnotLoadVideos);
        expect(requests, isEmpty);
      });

      test('source-bound Watch comments stay with the admitted account',
          () async {
        await saveVideoRoute(first: primary);
        final state = await open(
            selection: WatchVideoSelection.fromVideo(
                const Video(videoId: recording),
                originatingAccount: firstBackup));
        expect(state.video?.watchSource?.accountId, firstBackup.accountId);
        final comments = CommentsCubit.forVideo(state.video!);
        addTearDown(comments.close);
        final loaded =
            await comments.stream.firstWhere((value) => !value.loadingComments);
        expect(loaded.error, isEmpty);
        expect(
            requests
                .where((uri) =>
                    uri.path == '/api/v1/videos/$recording' ||
                    uri.path == '/api/v1/comments/$recording')
                .map((uri) => (uri.host, uri.path)),
            [
              ('watch-b.example', '/api/v1/videos/$recording'),
              ('watch-b.example', '/api/v1/comments/$recording'),
            ]);
      });
    });

    group('metadata backend status', () {
      const recording = 'abc123XYZ09';
      late ControlledMetadataService metadata;
      late TestAppCubit app;
      late TestSettingsCubit settings;
      late MetadataStatusPlayerCubit player;
      late DownloadManagerCubit downloads;
      late VideoCubit video;
      late BackendPlayback initialRequest;

      setUp(() async {
        service = metadata = ControlledMetadataService();
        app = TestAppCubit(AppState(0, null, HomeLayout()));
        app.intentDataStreamSubscription =
            const Stream<void>.empty().listen((_) {});
        await app.stream.firstWhere((state) => state.server != null);
        settings = TestSettingsCubit(SettingsState.init(), app);
        player = MetadataStatusPlayerCubit(
            PlayerState(playQueue: ListQueue()), settings);
        downloads = DownloadManagerCubit(const DownloadManagerState(), player);
        video = VideoCubit(
            VideoState.init(videoId: recording), downloads, player, settings);
        await metadata.waitForRequests(1);
        final selector = BackendSelector(
            'ROUTE',
            const [
              BackendOption('0', 'First'),
              BackendOption('1', 'Second'),
              BackendOption('2', 'Third'),
            ],
            automaticFallback: true);
        initialRequest = BackendPlayback(selector.withSelection(
            const Server(url: 'https://inv.example'), '0'));
      });

      tearDown(() async {
        if (!video.isClosed) await video.close();
        for (final response in metadata.responses) {
          if (!response.isCompleted) {
            response.complete(Video(videoId: recording));
          }
        }
        if (!metadata.backupResponse.isCompleted) {
          metadata.backupResponse.complete(null);
        }
        if (!metadata.explicitResponse.isCompleted) {
          metadata.explicitResponse.complete(null);
        }
        await downloads.close();
        if (!player.isClosed) await player.close();
        await settings.close();
        await app.close();
      });

      Future<BackendPlayback> enableBackup() async {
        final selected = await db.getCurrentlySelectedServer();
        const backup = Server(
            url: 'https://backup.example', id: 'watch-backup', name: 'Backup');
        await db.upsertServer(backup);
        await PlaybackInstanceFallback.save(db, backup.accountId);
        metadata.eligibleBackup = backup;
        final previous = metadata.responses.single;
        metadata.responses.clear();
        metadata.observers.clear();
        metadata.loadObservers.clear();
        await video.close();
        video = VideoCubit(
            VideoState.init(videoId: recording), downloads, player, settings,
            selection: WatchVideoSelection.fromVideo(
                const Video(videoId: recording, isListed: true)));
        previous.complete(Video(videoId: recording));
        await metadata.waitForRequests(1);
        metadata.observers.single!(BackendPlayback(selected));
        return BackendPlayback.instanceFallback(selected, backup);
      }

      test(
          'Watch queue respects hidden suggestions and keeps Play Recommended Next',
          () async {
        const next = Video(videoId: 'recommended');
        const current = Video(videoId: recording, recommendedVideos: [
          Video(videoId: recording, title: 'Again'),
          Video(videoId: 'upcoming001', title: 'Premiere', isUpcoming: true),
          next,
          next,
          Video(videoId: 'hidden00001', filterHide: true),
        ]);
        await settings.setPlayRecommendedNext(true);
        expect(video.playbackQueue(current), [current, next]);
        await settings.setHideSuggestedVideos(true);
        expect(video.playbackQueue(current), [current]);
        expect(settings.state.playRecommendedNext, isTrue);
        await settings.setDistractionFreeMode(true);
        await settings.setHideSuggestedVideos(false);
        expect(video.playbackQueue(current), [current]);
        await settings.setDistractionFreeMode(false);
        expect(video.playbackQueue(current), [current, next]);
        await settings.setPlayRecommendedNext(false);
        expect(video.playbackQueue(current), [current]);
      });

      test('Watch queue excludes dismissed suggestions and blocked channels',
          () async {
        final recommendations =
            RecommendationService.forProfile(db, db.profileId);
        const dismissed = Video(videoId: 'dismissed01', title: 'Dismissed');
        const creator = 'UC1234567890123456789012';
        const blocked =
            Video(videoId: 'blocked0001', title: 'Blocked', authorId: creator);
        const next = Video(videoId: 'suggested01', title: 'Suggestion');
        const current = Video(videoId: recording, recommendedVideos: [
          dismissed,
          Video(videoId: 'blocked0002', title: 'Other', authorId: creator),
          next
        ]);
        await settings.setPlayRecommendedNext(true);
        await recommendations.feedback(dismissed, RecommendationDomain.video,
            RecommendationFeedback.notInterested);
        await recommendations.feedback(
            blocked, RecommendationDomain.video, RecommendationFeedback.block);
        expect(
            recommendations.eligibleVideos(current.recommendedVideos), [next]);
        expect(video.playbackQueue(current), [current, next]);
      });

      test('public Watch 404 opens B only on an explicit choice', () async {
        final route = await enableBackup();
        final failed = video.stream.firstWhere((state) => !state.loadingVideo);
        metadata.responses.single.completeError(InvidiousServiceError(
            'Not found',
            statusCode: 404,
            responseWasHtml: true));
        await failed;
        expect(video.state.recordingFailure?.backup?.accountId,
            route.server.accountId);
        expect(metadata.backupRequests, isEmpty);
        expect(metadata.explicitAttempts, isEmpty);

        final opened = video.tryRecordingBackup();
        await video.tryRecordingBackup();
        expect(metadata.explicitAttempts, [route.server]);
        metadata.explicitResponse.complete(Video(
            videoId: recording,
            title: 'Original recording',
            playbackConnection: route));
        await opened;
        expect(video.state.video?.title, 'Original recording');
        expect(video.state.video?.playbackConnection, same(route));
        expect(route.takeInitialPlaybackHandoff(), isTrue);
        expect(
            (await db.getCurrentlySelectedServer()).url, 'https://inv.example');
      });

      test('a Watch ID without public origin stays on its original account',
          () async {
        final backup = await enableBackup();
        await video.close();
        metadata.responses.single.complete(Video(videoId: recording));
        final nextRequest = metadata.responses.length + 1;
        video = VideoCubit(
            VideoState.init(videoId: recording), downloads, player, settings);
        await metadata.waitForRequests(nextRequest);
        final failed = video.stream.firstWhere((state) => !state.loadingVideo);
        final request = BackendPlayback(await db.getCurrentlySelectedServer());
        metadata.observers.last!(request);
        metadata.responses.last
            .completeError(InvidiousServiceError('Not found', statusCode: 404));
        await failed;
        expect(video.state.recordingFailure?.backup, isNull);
        expect(metadata.backupRequests, isEmpty);
        await db.useServer(backup.server);
        final requestCount = metadata.responses.length;
        await video.onReady();
        expect(metadata.responses, hasLength(requestCount));
        expect(video.state.recordingFailure?.instance?.accountId,
            request.server.accountId);
      });

      for (final error in [
        PrivateRecordingPlaceholder(200),
        InvidiousServiceError('Unavailable',
            statusCode: 404, errorCode: 'Video unavailable'),
        InvidiousServiceError('Too many requests',
            statusCode: 429, retryAfter: const Duration(minutes: 1)),
      ]) {
        test('Watch ${error.message} stays on the original instance', () async {
          await enableBackup();
          final failed =
              video.stream.firstWhere((state) => !state.loadingVideo);
          metadata.responses.single.completeError(error);
          await failed;
          expect(video.state.recordingFailure?.cause, same(error));
          expect(video.state.recordingFailure?.backup, isNull);
          expect(metadata.explicitAttempts, isEmpty);
          expect(metadata.backupRequests, isEmpty);
          if (error.isRateLimited) {
            expect(video.state.recordingFailure?.retryAt, isNotNull);
            await video.onReady();
            expect(metadata.responses, hasLength(1));
          }
        });
      }

      test('a Watch backup cooldown leaves Retry on A available', () async {
        await enableBackup();
        Future<void> failPrimary() async {
          final failed =
              video.stream.firstWhere((state) => !state.loadingVideo);
          metadata.responses.last.completeError(
              InvidiousServiceError('Not found', statusCode: 404));
          await failed;
        }

        await failPrimary();
        final opened = video.tryRecordingBackup();
        metadata.explicitResponse.completeError(InvidiousServiceError(
            'Too many requests',
            statusCode: 429,
            retryAfter: const Duration(minutes: 1)));
        await opened;
        expect(video.state.recordingFailure?.instance?.name, 'Backup');
        expect(video.state.recordingFailure?.retryAt, isNull);

        final retry = video.onReady();
        await metadata.waitForRequests(2);
        await failPrimary();
        await retry;
        expect(metadata.responses, hasLength(2));
        expect(video.state.recordingFailure?.backup, isNull);
      });

      testWidgets('Watch displays the 404 stage and status in Details',
          (tester) async {
        await tester.pumpWidget(MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
              body: WatchRecordingFailureView(
                  cubit: video,
                  state: video.state.copyWith(
                      recordingFailure: WatchRecordingFailure(
                          InvidiousServiceError('No route',
                              statusCode: 404, responseWasHtml: true),
                          const Server(
                              url: 'https://private.example', name: 'Origin'),
                          backup: const Server(
                              url: 'https://backup.example',
                              name: 'Backup'))))),
        ));
        expect(
            find.text('Origin couldn’t load this recording.'), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);
        expect(find.text('Try on Backup'), findsOneWidget);
        expect(find.textContaining('404'), findsNothing);
        await tester.tap(find.text('Details'));
        await tester.pumpAndSettle();
        expect(find.textContaining('HTTP status 404'), findsOneWidget);
        expect(find.textContaining('HTML'), findsOneWidget);
        expect(find.textContaining('private.example'), findsNothing);
      });

      test('a terminal retryable metadata failure opens one selected backup',
          () async {
        final backup = await enableBackup();
        final loaded = video.stream.firstWhere((state) => !state.loadingVideo);
        metadata.responses.single.completeError(
            InvidiousServiceError('Unavailable', statusCode: 503));
        await metadata.backupStarted.future.timeout(const Duration(seconds: 3));
        expect(video.state.retryingVideo, isFalse);
        expect(metadata.backupRequests.single.playbackConnection!.server.url,
            'https://inv.example');
        metadata.backupResponse.complete(Video(
            videoId: recording,
            title: 'Backup result',
            playbackConnection: backup));
        await loaded;
        expect(metadata.backupRequests, hasLength(1));
        expect(video.state.video?.title, 'Backup result');
        expect(video.state.video?.playbackConnection, same(backup));
        expect(video.state.retryingVideo, isFalse);
        expect(
            (await db.getCurrentlySelectedServer()).url, 'https://inv.example');
      });

      for (final status in [401, 403, 429, 503]) {
        test('HTTP $status with access limits never opens the backup',
            () async {
          await enableBackup();
          final failed =
              video.stream.firstWhere((state) => !state.loadingVideo);
          metadata.responses.single.completeError(InvidiousServiceError(
              'Request not allowed',
              statusCode: status,
              retryAfter: status == 503 ? const Duration(seconds: 60) : null));
          await failed;
          expect(metadata.backupRequests, isEmpty);
          expect(video.state.error, 'Request not allowed');
        });
      }

      test('a fresh metadata request retires a pending backup', () async {
        final backup = await enableBackup();
        metadata.responses.single.completeError(
            InvidiousServiceError('Unavailable', statusCode: 503));
        await metadata.backupStarted.future.timeout(const Duration(seconds: 3));
        final retry = video.onReady();
        expect(metadata.backupCurrent!(), isFalse);
        metadata.backupResponse.complete(Video(
            videoId: recording,
            title: 'Stale backup',
            playbackConnection: backup));
        await metadata.waitForRequests(2);
        metadata.responses.last
            .complete(Video(videoId: recording, title: 'Primary result'));
        await retry;
        expect(video.state.video?.title, 'Primary result');
        expect(video.state.error, isEmpty);
        expect(metadata.backupRequests, hasLength(1));
      });

      for (final listed in [false, null]) {
        test('direct autoplay does not grant a public handoff (listed $listed)',
            () async {
          final screen = VideoCubit(
              VideoState.init(videoId: recording), downloads, player, settings,
              prepareAutoplay: true);
          addTearDown(screen.close);
          await metadata.waitForRequests(2);
          final connection =
              BackendPlayback(await db.getCurrentlySelectedServer());
          metadata.observers.last!(connection);
          final loaded =
              screen.stream.firstWhere((state) => !state.loadingVideo);
          metadata.responses.last.complete(Video(
              videoId: recording,
              isListed: listed,
              dashUrl: 'https://inv.example/api/manifest/dash/id/$recording',
              playbackSourceId: Object(),
              playbackConnection: connection));
          final admitted = (await loaded).video!;
          expect(admitted.canRoutePublicly, isFalse);
          expect(admitted.watchSource, isNotNull);
          expect(connection.takeInitialPlaybackHandoff(), isFalse);
        });
      }

      test('publishes each metadata request and retains it on success',
          () async {
        metadata.observers.single!(initialRequest);
        expect(video.state.requestedBackend, same(initialRequest));
        expect(video.state.loadingVideo, isTrue);
        final alternate = initialRequest.next()!;
        metadata.observers.single!(alternate);
        expect(video.state.requestedBackend, same(alternate));
        final loaded = video.stream.firstWhere((state) => !state.loadingVideo);
        metadata.responses.single.complete(Video(videoId: recording));
        await loaded;
        expect(video.state.requestedBackend, same(alternate));
        expect(video.state.error, isEmpty);
      });

      test('failed request remains visible and retry clears the old snapshot',
          () async {
        final alternate = initialRequest.next()!;
        metadata.observers.single!(alternate);
        final failed = video.stream.firstWhere((state) => !state.loadingVideo);
        metadata.responses.single.completeError(StateError('Unavailable'));
        await failed;
        expect(video.state.requestedBackend, same(alternate));
        expect(video.state.error, coulnotLoadVideos);
        final retry = video.onReady();
        expect(video.state.requestedBackend, isNull);
        expect(video.state.loadingVideo, isTrue);
        metadata.observers.last!(initialRequest);
        metadata.responses.last.complete(Video(videoId: recording));
        await retry;
        expect(video.state.requestedBackend, same(initialRequest));
      });

      for (final accessState in ['waiting', 'disabled']) {
        test(
            'NerdVPN $accessState metadata failure preserves actionable advice',
            () async {
          final error = NerdVpnAccessRequired(accessState);
          final failed =
              video.stream.firstWhere((state) => !state.loadingVideo);
          metadata.responses.single.completeError(error);
          await failed;

          expect(video.state.video, isNull);
          expect(video.state.error, error.toString());
          expect(video.state.error, isNot(coulnotLoadVideos));
          if (accessState == 'waiting') {
            expect(video.state.error, contains('not approved API access'));
            expect(video.state.error, contains('Check eligibility'));
          } else {
            expect(video.state.error, isNot(contains('not approved')));
          }

          final retry = video.onReady();
          expect(video.state.error, isEmpty);
          metadata.responses.last.complete(Video(videoId: recording));
          await retry;
          expect(video.state.error, isEmpty);
          expect(video.state.video?.videoId, recording);
        });
      }

      test('only slow automatic retry on the current load shows a notice',
          () async {
        void Function()? showRetryNotice;
        Future<void> reload() =>
            runZoned(video.onReady, zoneSpecification: ZoneSpecification(
                createTimer: (self, parent, zone, duration, callback) {
              if (duration != const Duration(milliseconds: 2500)) {
                return parent.createTimer(zone, duration, callback);
              }
              final timer = parent.createTimer(
                  zone, const Duration(minutes: 1), callback);
              showRetryNotice = () {
                timer.cancel();
                zone.run(callback);
              };
              return timer;
            }));

        final oldObserver = metadata.loadObservers.single!;
        expect(oldObserver.isCurrent(), isTrue);
        expect(video.state.retryingVideo, isFalse);
        oldObserver.onRetry();
        expect(video.state.retryingVideo, isFalse);
        expect(video.state.loadingVideo, isTrue);

        metadata.observers.single!(initialRequest.next()!);
        expect(video.state.retryingVideo, isFalse);
        final retry = reload();
        expect(video.state.retryingVideo, isFalse);
        expect(oldObserver.isCurrent(), isFalse);
        oldObserver.onRetry();
        expect(video.state.retryingVideo, isFalse);
        metadata.responses.first.complete(Video(videoId: 'old-result'));
        final currentObserver = metadata.loadObservers.last!;
        currentObserver.onRetry();
        expect(video.state.retryingVideo, isFalse);
        showRetryNotice!();
        expect(video.state.retryingVideo, isTrue);
        metadata.responses.last.complete(Video(videoId: recording));
        await retry;
        expect(video.state.retryingVideo, isFalse);
        expect(video.state.video?.videoId, recording);
        currentObserver.onRetry();
        expect(video.state.retryingVideo, isFalse);

        final failure = reload();
        showRetryNotice!();
        expect(video.state.retryingVideo, isFalse); // Slow initial GET only.
        metadata.loadObservers.last!.onRetry();
        expect(video.state.retryingVideo, isTrue);
        metadata.responses.last.completeError(StateError('Unavailable'));
        await failure;
        expect(video.state.retryingVideo, isFalse);
        expect(video.state.error, coulnotLoadVideos);

        final superseded = reload();
        metadata.loadObservers.last!.onRetry();
        final retiredTimer = showRetryNotice!;
        final pending = reload();
        retiredTimer();
        expect(video.state.retryingVideo, isFalse);
        metadata.responses[metadata.responses.length - 2]
            .complete(Video(videoId: recording));
        await superseded;
        final finalObserver = metadata.loadObservers.last!;
        final snapshot = video.state;
        final closing = video.close();
        expect(finalObserver.isCurrent(), isFalse);
        finalObserver.onRetry();
        showRetryNotice!();
        expect(video.state, same(snapshot));
        await closing;
        metadata.responses.last.complete(Video(videoId: recording));
        await pending;
        expect(video.state, same(snapshot));
      });

      test('old loads and disposal cannot publish request snapshots', () async {
        final oldObserver = metadata.observers.single!;
        final retry = video.onReady();
        metadata.observers.last!(initialRequest);
        oldObserver(initialRequest.next()!);
        expect(video.state.requestedBackend, same(initialRequest));
        metadata.responses.first.complete(Video(videoId: 'old-result'));
        await Future<void>.delayed(Duration.zero);
        expect(video.state.video, isNull);
        final snapshot = video.state;
        final closing = video.close();
        metadata.observers.last!(initialRequest.next()!);
        expect(video.state, same(snapshot));
        await closing;
        metadata.responses.last.complete(Video(videoId: recording));
        await retry;
        expect(video.state, same(snapshot));
      });

      testWidgets('loaded details hide metadata and playback requests',
          (tester) async {
        Future<void> update(VoidCallback change) async {
          // The real player lifecycle persists session changes in the database.
          await tester.runAsync(() async => change());
          await tester.pumpAndSettle();
        }

        final loaded = video.state.copyWith(
            loadingVideo: false,
            requestedBackend: initialRequest,
            video: Video(videoId: recording));
        final alternate = initialRequest.next()!;
        try {
          await tester.pumpWidget(MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: BlocProvider<PlayerCubit>.value(
                value: player,
                child: Scaffold(body: VideoBackendStatus(state: loaded))),
          ));
          expect(find.byType(BackendRequestIndicator), findsNothing);
          await update(() => player.showState(player.state.copyWith(
              currentlyPlaying: loaded.video,
              requestedBackend: initialRequest)));
          expect(find.byType(BackendRequestIndicator), findsNothing);
          await update(() {
            expect(player.setRequestedBackend(recording, alternate), isTrue);
          });
          expect(find.byType(BackendRequestIndicator), findsNothing);
          await update(() {
            expect(player.setRequestedBackend(recording, null), isTrue);
          });
          expect(find.byType(BackendRequestIndicator), findsNothing);
          expect(tester.takeException(), isNull);
        } finally {
          // Drain session writes outside fake async even if an assertion fails.
          await tester.runAsync(() async {
            player.showState(player.state
                .copyWith(currentlyPlaying: null, requestedBackend: null));
            await player.close();
          });
        }
      });

      testWidgets('details show the last backend request during load and error',
          (tester) async {
        Future<void> show(VideoState state) => tester.pumpWidget(MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: BlocProvider<PlayerCubit>.value(
                  value: player,
                  child: Scaffold(body: VideoBackendStatus(state: state))),
            ));
        final initial = video.state.copyWith(requestedBackend: initialRequest);
        await show(initial);
        expect(find.textContaining('First'), findsOneWidget);
        expect(find.byType(BackendRetryNotice), findsNothing);
        final alternate = initialRequest.next()!;
        final retrying = initial.copyWith(requestedBackend: alternate);
        await show(retrying);
        expect(find.byType(BackendRetryNotice), findsOneWidget);
        expect(find.textContaining('Second'), findsNWidgets(2));
        await show(
            retrying.copyWith(loadingVideo: false, error: 'Unavailable'));
        expect(find.byType(BackendRetryNotice), findsNothing);
        expect(find.textContaining('Second'), findsOneWidget);
        expect(
            find.text('Couldn’t resume playback after trying 1 alternative.'),
            findsOneWidget);
        await show(initial.copyWith(
            requestedBackend: null,
            video: Video(videoId: 'old', backendPlayback: alternate)));
        expect(find.textContaining('Second'), findsNothing);
        expect(find.byType(BackendRequestIndicator), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    });

    group('optional dislikes', () {
      late DelayedDislikesService dislikes;
      late TestAppCubit app;
      late TestSettingsCubit settings;
      late TestPlayerCubit player;
      late DownloadManagerCubit downloads;
      late VideoCubit video;

      setUp(() async {
        service = dislikes = DelayedDislikesService();
        app = TestAppCubit(AppState(0, null, HomeLayout()));
        app.intentDataStreamSubscription =
            const Stream<void>.empty().listen((_) {});
        await app.stream.firstWhere((state) => state.server != null);
        settings = TestSettingsCubit(SettingsState.init(), app);
        await settings.setUseReturnYoutubeDislike(true);
        player = TestPlayerCubit(PlayerState(playQueue: ListQueue()), settings);
        downloads = DownloadManagerCubit(const DownloadManagerState(), player);
        video = VideoCubit(VideoState.init(videoId: 'pending-dislikes'),
            downloads, player, settings);
        await dislikes.requested.future;
      });

      tearDown(() async {
        if (!video.isClosed) await video.close();
        await downloads.close();
        await player.close();
        await settings.close();
        await app.close();
      });

      test('publishes video before optional dislikes finish', () async {
        expect(video.state.loadingVideo, isFalse);
        expect(video.state.video?.videoId, 'pending-dislikes');
        expect(video.state.dislikes, isNull);
        final loadedVideo = video.state.video;
        video.onDownload();
        final updated =
            video.stream.firstWhere((state) => state.dislikes == 42);
        dislikes.responses.single.complete(Dislike(42));
        await updated;

        expect(video.state.video, same(loadedVideo));
        expect(video.state.loadingVideo, isFalse);
        expect(video.state.downloading, isTrue);
        expect(video.state.error, isEmpty);

        await video.onReady();
        final estimateUpdated =
            video.stream.firstWhere((state) => state.estimatedLikes == 123);
        dislikes.responses.last.complete(Dislike(null, likes: 123));
        await estimateUpdated;
        expect(video.state.dislikes, 42);
      });

      test('ignores dislike responses from an older load or after close',
          () async {
        await video.onReady();
        expect(dislikes.responses, hasLength(2));
        final updated =
            video.stream.firstWhere((state) => state.dislikes == 42);
        dislikes.responses.last.complete(Dislike(42, likes: 123));
        await updated;
        dislikes.responses.first.complete(Dislike(7, likes: 456));
        await Future<void>.delayed(Duration.zero);
        expect(video.state.dislikes, 42);
        expect(video.state.estimatedLikes, 123);

        await video.onReady();
        await video.close();
        dislikes.responses.last.complete(Dislike(99, likes: 789));
        await Future<void>.delayed(Duration.zero);
        expect(video.state.dislikes, 42);
        expect(video.state.estimatedLikes, 123);
      });
    });

    for (final (hasManifest, emptyLists, directLink) in [
      (true, false, false),
      (false, false, false),
      (false, true, false),
      (true, false, true),
    ]) {
      test(
          'a public Watch tap only reuses a playable first reply (DASH $hasManifest, empty lists $emptyLists, direct link $directLink)',
          () async {
        const id = 'watchClip01';
        const manifest = 'https://inv.example/api/manifest/dash/id/$id';
        final requests = <Uri>[];
        final client = MockClient((request) async {
          if (request.url.path != '/api/v1/videos/$id') {
            return http.Response('[]', 200, request: request);
          }
          requests.add(request.url);
          return http.Response(
              jsonEncode({
                'videoId': id,
                'title': 'Public recording',
                'isListed': true,
                'lengthSeconds': 120,
                if (hasManifest || requests.length > 1) 'dashUrl': manifest,
                if (emptyLists) 'formatStreams': [],
                if (emptyLists) 'adaptiveFormats': [],
                'description': requests.length == 1 ? 'Earlier' : 'Current',
                if (requests.length > 1)
                  'recommendedVideos': [
                    {'videoId': 'related0001', 'title': 'Fresh'}
                  ],
              }),
              200,
              request: request,
              headers: {'content-type': 'application/json'});
        });
        addTearDown(client.close);
        service = Service(httpClient: client);
        final app = TestAppCubit(AppState(0, null, HomeLayout()));
        app.intentDataStreamSubscription =
            const Stream<void>.empty().listen((_) {});
        addTearDown(app.close);
        await app.stream.firstWhere((state) => state.server != null);
        final settings = TestSettingsCubit(SettingsState.init(), app);
        addTearDown(settings.close);
        await settings.setUseReturnYoutubeDislike(false);
        final player = TestPlayerCubit(PlayerState.init(null), settings);
        player.audioSession = await AudioSession.instance;
        addTearDown(player.close);
        final downloads =
            DownloadManagerCubit(const DownloadManagerState(), player);
        addTearDown(downloads.close);
        final selection = WatchVideoSelection.fromVideo(
            const Video(videoId: id, isListed: true));
        expect(selection.publicContent, isTrue);
        final VideoCubit screen;
        if (directLink) {
          screen = VideoCubit(
              VideoState.init(videoId: id), downloads, player, settings,
              startAt: const Duration(seconds: 12), prepareAutoplay: true);
        } else {
          WatchCardPreparation.start(
              selection, id, downloads, player, settings);
          screen = WatchCardPreparation.take(
              selection, id, downloads, player, settings)!;
        }
        addTearDown(screen.close);
        final state = await screen.stream.firstWhere((s) => !s.loadingVideo);
        expect(state.error, isEmpty);
        final admitted = state.video!;
        expect(admitted.canRoutePublicly, isTrue);
        expect(admitted.playbackConnection!.activityRoute, isNull);
        expect(admitted.dashUrl, hasManifest ? manifest : null);
        expect(requests.single.queryParameters['fields'],
            directLink ? isNull : contains('dashUrl'));

        expect(
            await screen.startWatchAutoplay(
                isCurrent: () => true, selectedByUser: true),
            isTrue);
        expect(player.state.mediaCommand, isNotNull);
        expect(player.state.currentlyPlaying?.dashUrl, manifest);
        if (hasManifest) {
          expect(requests, hasLength(1));
          expect(player.state.currentlyPlaying?.playbackSourceId,
              same(admitted.playbackSourceId));
          if (directLink) {
            expect(player.state.startAt, const Duration(seconds: 12));
            expect(player.state.currentlyPlaying?.description, 'Earlier');
          }
          expect(
              await screen.startWatchAutoplay(
                  isCurrent: () => true, selectedByUser: true),
              isTrue);
        }
        expect(requests, hasLength(2));
        expect(requests.last.queryParameters['fields'], isNull);
        expect(player.state.currentlyPlaying?.playbackSourceId,
            isNot(same(admitted.playbackSourceId)));
        expect(player.state.currentlyPlaying?.description, 'Current');
        player.setEvent(const MediaEvent(
            state: MediaState.playing,
            type: MediaEventType.playbackSample,
            value: Duration(seconds: 1)));
        await pumpEventQueue();
        expect(player.state.currentlyPlaying?.description, 'Current');
        expect(player.state.currentlyPlaying?.recommendedVideos.single.title,
            'Fresh');
        expect(requests, hasLength(2));
      });
    }

    test('Watch returns a retryable handoff failure before queue admission',
        () async {
      final app = TestAppCubit(AppState(0, null, HomeLayout()));
      app.intentDataStreamSubscription =
          const Stream<void>.empty().listen((_) {});
      final settings = TestSettingsCubit(SettingsState.init(), app);
      const previous = Video(videoId: 'previous');
      final player = TestPlayerCubit(
          PlayerState.init([previous]).copyWith(currentlyPlaying: previous),
          settings);
      addTearDown(app.close);
      addTearDown(settings.close);
      addTearDown(player.close);
      player.captureManualMusicReadiness =
          () => throw StateError('fixture pre-command failure');

      expect(
          await player.playWatchFromDetails([_videoWithFallback('candidate')],
              selectedByUser: true, isCurrent: () => true),
          isFalse);
      expect(player.state.currentlyPlaying, previous);
      expect(player.state.mediaCommand, isNull);
    });

    for (final (queueEdited, hideSuggestions) in [
      (false, false),
      (true, false),
      (false, true),
      (true, true),
    ]) {
      test(
          'Watch dispatch precedes details and keeps queue ownership (edited = $queueEdited, hidden = $hideSuggestions)',
          () async {
        service = FakeService();
        final app = TestAppCubit(AppState(0, null, HomeLayout()));
        app.intentDataStreamSubscription =
            const Stream<void>.empty().listen((_) {});
        final settings = TestSettingsCubit(
            SettingsState.init().copyWith(settings: {
              playRecommendedNextSettingName:
                  SettingsValue(playRecommendedNextSettingName, 'true'),
            }),
            app);
        final player = TestPlayerCubit(PlayerState.init(null), settings);
        player.audioSession = await AudioSession.instance;
        addTearDown(app.close);
        addTearDown(settings.close);
        addTearDown(player.close);
        final source = Object();
        final candidate = _videoWithFallback('candidate').copyWith(
            isListed: true,
            adaptiveFormats: [],
            author: 'Recording author',
            playbackSourceId: source);
        final detailsRequested = Completer<void>();
        final response = Completer<Video>();
        const recommended = Video(videoId: 'recommended');
        const manuallyQueued = Video(videoId: 'manual');

        expect(
            await player.playWatchFromDetails([candidate],
                selectedByUser: true,
                isCurrent: () => true,
                loadDetails: ({required isCurrent}) async {
                  expect(isCurrent(), isTrue);
                  detailsRequested.complete();
                  return response.future;
                }),
            isTrue);
        final command = player.state.mediaCommand;
        expect(command, isNotNull);
        expect(detailsRequested.isCompleted, isFalse);
        player.setEvent(const MediaEvent(
            state: MediaState.playing,
            type: MediaEventType.playbackSample,
            value: Duration(milliseconds: 50)));
        await detailsRequested.future;
        if (hideSuggestions) await settings.setHideSuggestedVideos(true);
        if (queueEdited) player.queueVideos([manuallyQueued]);
        final enriched = player.stream.firstWhere(
            (state) => state.currentlyPlaying?.title == 'Display title');
        response.complete(Video(
            videoId: candidate.videoId,
            title: 'Display title',
            recommendedVideos: const [recommended]));
        await enriched;
        expect(player.state.currentlyPlaying?.author, 'Recording author');
        expect(player.state.currentlyPlaying?.playbackSourceId, same(source));
        expect(player.state.mediaCommand, same(command));
        expect(player.state.playQueue, [
          if (queueEdited)
            manuallyQueued.videoId
          else if (!hideSuggestions)
            recommended.videoId,
        ]);
      });
    }

    test('retry clears a failed instance response and loads the video',
        () async {
      service = FailingVideoService();
      final app = TestAppCubit(AppState(0, null, HomeLayout()));
      app.intentDataStreamSubscription =
          const Stream<void>.empty().listen((_) {});
      await app.stream.firstWhere((state) => state.server != null);
      final settings = TestSettingsCubit(SettingsState.init(), app);
      final player =
          TestPlayerCubit(PlayerState(playQueue: ListQueue()), settings);
      final downloads =
          DownloadManagerCubit(const DownloadManagerState(), player);
      final video = VideoCubit(
          VideoState.init(videoId: 'retry-video'), downloads, player, settings);

      await video.stream.firstWhere((state) => !state.loadingVideo);
      expect(video.state.error, coulnotLoadVideos);
      service = FakeService();
      final pending = video.onReady();
      expect(video.state.error, isEmpty);
      expect(video.state.loadingVideo, isTrue);
      await pending;
      expect(video.state.error, isEmpty);
      expect(video.state.loadingVideo, isFalse);
      expect(video.state.video?.videoId, 'retry-video');

      await video.close();
      await downloads.close();
      await player.close();
      await settings.close();
      await app.close();
    });

    test('If youtube dislike is down, it should not break the video loading',
        () async {
      // using service that will fail on dislikes
      service = FakeService();

      final loggedIn = await service.isLoggedIn();
      final settingsCubit = TestSettingsCubit(
          SettingsState.init(), TestAppCubit(AppState(0, null, HomeLayout())));

      // using youtube dislikes
      await settingsCubit.setUseReturnYoutubeDislike(true);

      final player =
          TestPlayerCubit(PlayerState(playQueue: ListQueue()), settingsCubit);
      final downloadManager =
          DownloadManagerCubit(const DownloadManagerState(), player);
      final video = VideoCubit(
          VideoState(videoId: 'dQw4w9WgXcQ', isLoggedIn: loggedIn),
          downloadManager,
          player,
          settingsCubit);
      await video.onReady();

      expect(video.state.error, '');

      await video.close();
      await downloadManager.close();
      await player.close();
      await settingsCubit.close();
    });
  });

  group('VideoPlayerCubit fallback', () {
    late TestSettingsCubit settings;
    late RecordingPlayerCubit player;
    late TestVideoPlayerCubit cubit;
    late RecordingPlayerController controller;
    setUp(() async {
      db = await createPlayerTestDatabase();
      const server = Server(url: 'https://inv.example');
      await db.upsertServer(server);
      await db.useServer(server);
      service = Service(
          httpClient: MockClient((_) async => http.Response('<MPD/>', 200)));
      settings = TestSettingsCubit(
          SettingsState.init(), TestAppCubit(AppState(0, null, HomeLayout())));
      player =
          RecordingPlayerCubit(PlayerState(playQueue: ListQueue()), settings);
      cubit = TestVideoPlayerCubit(
        VideoPlayerState(
          colors: ColorScheme.fromSeed(seedColor: Colors.blue),
          overFlowTextColor: Colors.white,
          key: GlobalKey(),
          video: Video(
            videoId: 'video-id',
            dashUrl: 'https://inv.example/manifest.mpd',
            formatStreams: [
              _stream('https://r1.googlevideo.com/video.mp4', '360p',
                  itag: '18'),
            ],
          ),
        ),
        player,
        settings,
      );
      controller = RecordingPlayerController();
      cubit.videoController = controller;
      final initialSource = controller
          .waitForSource('https://inv.example/manifest.mpd?local=true');
      final initialSetup = cubit.waitForSeekCount(1);
      cubit.playVideo(false);
      await initialSource;
      await initialSetup;
    });

    tearDown(() async {
      service = Service();
      if (!cubit.isClosed) await cubit.close();
      await player.close();
      await settings.close();
      await db.close();
    });

    test('resolves a signed DASH source before starting the native player',
        () async {
      const original =
          'https://inv.example/companion/api/manifest/dash/id/signed';
      const signed = '$original?local=true&check=test-signature';
      final requests = <Uri>[];
      service = Service(httpClient: MockClient((request) async {
        requests.add(request.url);
        if (request.url.queryParameters.containsKey('check')) {
          return http.Response('<MPD/>', 200);
        }
        if (request.url.path == '/watch') {
          return http.Response('''<video id="player"><source
            type="application/dash+xml" src="$signed"></video>''', 200);
        }
        return http.Response('No check ID.', 400);
      }));
      cubit.switchVideo(
          Video(
            videoId: 'signed',
            dashUrl: original,
            formatStreams: [
              _stream('https://inv.example/fallback.mp4', '360p')
            ],
          ),
          startAt: const Duration(seconds: 20));
      await controller.waitForSource(signed);
      await cubit.waitForSeekCount(2);
      expect(controller.sourceUrls, isNot(contains('$original?local=true')));
      expect(controller.sources.last.videoFormat, BetterPlayerVideoFormat.dash);
      expect(requests, hasLength(3));
      expect(requests.first.queryParameters['local'], 'true');
      expect(cubit.seekPositions, [Duration.zero, const Duration(seconds: 20)]);
    });

    test(
        'failed signed DASH recovery skips native retries and uses progressive',
        () async {
      var calls = 0;
      service = Service(httpClient: MockClient((request) async {
        calls++;
        return request.url.path == '/watch'
            ? http.Response('''<video id="player"><source
                type="application/dash+xml"
                src="/api/manifest/dash/id/broken?local=true&check=rejected"></video>''',
                200)
            : http.Response('No check ID.', 400);
      }));
      cubit.switchVideo(Video(
        videoId: 'broken',
        dashUrl: 'https://inv.example/api/manifest/dash/id/broken',
        formatStreams: [_stream('https://inv.example/fallback.mp4', '360p')],
      ));
      await controller.waitForSource('https://inv.example/fallback.mp4');
      expect(calls, 3);
      expect(controller.sourceUrls, [
        'https://inv.example/manifest.mpd?local=true',
        'https://inv.example/fallback.mp4'
      ]);
      expect(player.errorEvents, isEmpty);
    });

    test('skips a redirected DASH source and keeps playable qualities',
        () async {
      const dash = 'https://inv.example/api/manifest/dash/id/companion';
      const sd = 'https://inv.example/fallback-360.mp4';
      const hd = 'https://inv.example/fallback-720.mp4';
      final requests = <String>[];
      service = Service(httpClient: MockClient((request) async {
        requests.add(request.url.toString());
        return http.Response('', 302, headers: {
          'location': 'https://companion.example/companion/manifest.mpd',
        });
      }));
      cubit.switchVideo(Video(
        videoId: 'companion',
        dashUrl: dash,
        formatStreams: [_stream(sd, '360p'), _stream(hd, '720p')],
      ));

      await Future.any([
        controller.waitForSource('$dash?local=true'),
        controller.waitForSource(hd),
      ]);
      expect(controller.sourceUrls.last, hd);
      expect(cubit.getVideoTracks().toSet(), {'720p', '360p'});
      await cubit.selectVideoTrack(cubit.getVideoTracks().indexOf('360p'));
      await controller.waitForSource(sd);
      expect(requests, ['$dash?local=true']);
      expect(player.errorEvents, isEmpty);
    });

    test('uses adaptive tracks when a signed DASH manifest cannot be recovered',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const dash =
          'https://inv.example/api/manifest/dash/id/adaptive?local=true';
      const progressive = 'https://inv.example/fallback.mp4';
      const hd = 'https://r1.googlevideo.com/videoplayback?itag=137';
      const audio = 'https://r1.googlevideo.com/videoplayback?itag=140';
      final requests = <String>[];
      service = Service(httpClient: MockClient((request) async {
        requests.add(request.url.path);
        if (request.url.path == '/watch') throw http.ClientException('Closed');
        return http.Response('No check ID.', 400);
      }));
      AdaptiveFormat track(String url, String itag, String type,
              {String? size}) =>
          AdaptiveFormat('500-999', '100000', '0-499', url, itag, type,
              '1000000', '', 'RECTANGULAR', 'mp4', null, null, null,
              size: size);
      cubit.switchVideo(Video(
        videoId: 'adaptive',
        lengthSeconds: 90,
        dashUrl: dash,
        adaptiveFormats: [
          track(hd, '137', 'video/mp4; codecs="avc1.640028"',
              size: '1920x1080'),
          track(audio, '140', 'audio/mp4; codecs="mp4a.40.2"'),
          track('https://elsewhere.example/video', '136',
              'video/mp4; codecs="avc1.4d401f"',
              size: '1280x720'),
        ],
        formatStreams: [_stream(progressive, '360p')],
      ));
      await Future.any([
        controller.waitForSource(dash),
        controller.waitForSource(progressive),
      ]);
      final source = controller.sources.last;
      expect(source.url, dash);
      expect(source.videoFormat, BetterPlayerVideoFormat.dash);
      expect(source.useAsmsAudioTracks, isFalse);
      expect(
          source.inlineDashManifest,
          contains(
              'https://inv.example/videoplayback?itag=137&amp;host=r1.googlevideo.com'));
      expect(
          source.inlineDashManifest,
          contains(
              'https://inv.example/videoplayback?itag=140&amp;host=r1.googlevideo.com'));
      expect(source.inlineDashManifest,
          isNot(contains('https://r1.googlevideo.com')));
      expect(source.inlineDashManifest, isNot(contains('elsewhere.example')));
      expect(controller.sourceUrls, isNot(contains(progressive)));
      expect(requests, ['/api/manifest/dash/id/adaptive', '/watch']);
    });

    test('old native errors cannot skip a pending DASH resolution', () async {
      final requested = Completer<void>();
      final pending = Completer<http.Response>();
      service = Service(httpClient: MockClient((_) {
        requested.complete();
        return pending.future;
      }));
      const dash =
          'https://inv.example/api/manifest/dash/id/redirected?local=true';
      const hls = 'https://inv.example/live.m3u8?local=true';
      cubit.switchVideo(Video(
        videoId: 'redirected',
        hlsUrl: hls,
        dashUrl: dash,
        formatStreams: [_stream('https://inv.example/fallback.mp4', '360p')],
      ));
      await controller.waitForSource(hls);
      final oldListener = controller.listeners.single;
      oldListener(BetterPlayerEvent(BetterPlayerEventType.exception));
      await requested.future;
      oldListener(BetterPlayerEvent(BetterPlayerEventType.exception));
      await _waitForDeferredFallback();
      expect(controller.sourceUrls,
          isNot(contains('https://inv.example/fallback.mp4')));
      pending.complete(http.Response('<MPD/>', 200));
      await controller.waitForSource(dash);
      expect(player.errorEvents, isEmpty);
    });

    test('progressive preference does not preflight an unused DASH URL',
        () async {
      service = Service(httpClient: MockClient((_) async {
        fail('Unused DASH source should not add startup requests');
      }));
      await settings.setUseDash(false);
      cubit.switchVideo(Video(
        videoId: 'progressive',
        dashUrl: 'https://inv.example/api/manifest/dash/id/progressive',
        formatStreams: [_stream('https://inv.example/first.mp4', '360p')],
      ));
      await controller.waitForSource('https://inv.example/first.mp4');
      expect(
          controller.sources.last.videoFormat, BetterPlayerVideoFormat.other);
    });

    for (final close in [false, true]) {
      test(
          'ignores pending DASH resolution after ${close ? 'close' : 'switch'}',
          () async {
        final requested = Completer<void>();
        final pending = Completer<http.Response>();
        service = Service(httpClient: MockClient((request) {
          if (request.url.path != '/api/manifest/dash/id/old') {
            return Future.value(http.Response('<MPD/>', 200));
          }
          requested.complete();
          return pending.future;
        }));
        const oldUrl =
            'https://inv.example/api/manifest/dash/id/old?local=true';
        cubit.switchVideo(Video(videoId: 'old', dashUrl: oldUrl));
        await requested.future;
        if (close) {
          await cubit.close();
        } else {
          cubit.switchVideo(_videoWithFallback('new'));
          await controller
              .waitForSource('https://inv.example/new.mpd?local=true');
        }
        pending.complete(http.Response('<MPD/>', 200));
        await _waitForDeferredFallback();
        expect(controller.sourceUrls, isNot(contains(oldUrl)));
        expect(player.errorEvents, isEmpty);
      });
    }

    test('uninitialized progress cannot erase a pending resume position',
        () async {
      final setup = cubit.waitForSeekCount(cubit.seekPositions.length + 1);
      cubit.playVideo(false, startAt: const Duration(seconds: 1309));
      await setup;
      player.events.clear();
      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.progress));
      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.seekTo));
      expect(
          player.events.where((event) => event.type == MediaEventType.progress),
          isEmpty);

      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.initialized));
      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.progress));
      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.seekTo));
      expect(
          player.events.where((event) => event.type == MediaEventType.progress),
          isEmpty,
          reason: 'Initialization can precede the initial seek.');

      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.seekTo,
          parameters: {'duration': Duration.zero}));
      expect(player.events.last.type, MediaEventType.progress);
      expect(player.events.last.value, Duration.zero,
          reason: 'Seeking to the start must still work after initialization.');
    });

    testWidgets('media controls reach the decoder in PiP without frame ticks',
        (tester) async {
      const native = MethodChannel('better_player_channel');
      const events = MethodChannel('better_player_channel/videoEvents1');
      const subtitles = MethodChannel('videre/watch_local_subtitles');
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      const audioClient =
          MethodChannel('com.ryanheise.audio_service.client.methods');
      const audioHandler =
          MethodChannel('com.ryanheise.audio_service.handler.methods');
      final messenger = tester.binding.defaultBinaryMessenger;
      final cacheDirectory = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('videre-pip-cache-')))!;
      addTearDown(() => cacheDirectory.delete(recursive: true));
      messenger.setMockMethodCallHandler(pathProvider, (call) async {
        return switch (call.method) {
          'getTemporaryDirectory' ||
          'getApplicationSupportDirectory' =>
            cacheDirectory.path,
          _ => throw MissingPluginException(call.method),
        };
      });
      final nativeCalls = <MethodCall>[];
      for (final channel in [events, audioClient, audioHandler]) {
        messenger.setMockMethodCallHandler(channel, (_) async => null);
      }
      messenger.setMockMethodCallHandler(subtitles, (call) async {
        if (call.method == 'attachment') return null;
        throw MissingPluginException(call.method);
      });
      messenger.setMockMethodCallHandler(native, (call) async {
        nativeCalls.add(call);
        if (call.method == 'create') return {'textureId': 1};
        if (call.method == 'position') return 0;
        if (call.method == 'isPictureInPictureSupported') return true;
        if (call.method == 'setDataSource') {
          await messenger.handlePlatformMessage(
              events.name,
              const StandardMethodCodec().encodeSuccessEnvelope({
                'event': 'initialized',
                'duration': 60000,
                'width': 640,
                'height': 360,
                'isLiveStream': false,
              }),
              (_) {});
        }
        return null;
      });
      addTearDown(() {
        for (final channel in [
          native,
          events,
          subtitles,
          pathProvider,
          audioClient,
          audioHandler,
        ]) {
          messenger.setMockMethodCallHandler(channel, null);
        }
      });
      await tester.runAsync(() => settings.toggleDash(false));
      await tester.runAsync(player.close);
      player = RecordingPlayerCubit(
          PlayerState.init([cubit.state.video!]).copyWith(
              currentlyPlaying: cubit.state.video!.copyWith(lengthSeconds: 60),
              isMini: true,
              isHidden: false),
          settings);
      player.audioSession =
          (await tester.runAsync(() => AudioSession.instance))!;
      app_main.darkColorScheme = cubit.state.colors;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<PlayerCubit>.value(value: player),
          BlocProvider<SettingsCubit>.value(value: settings),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(body: Stack(children: [widgets.Player(844)])),
        ),
      ));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      final videoSurface = find.byType(BetterPlayer);
      expect(videoSurface, findsOneWidget,
          reason: 'Native calls before entering PiP: $nativeCalls');
      final decoder = tester.element(videoSurface).read<VideoPlayerCubit>();
      const pip = MethodChannel('puntito.simple_pip_mode');
      await messenger.handlePlatformMessage(pip.name,
          pip.codec.encodeMethodCall(const MethodCall('onPipEntered')), (_) {});
      tester.view.physicalSize = const Size(320, 180);
      await tester.pump();
      expect(player.state.isPip, isTrue);
      expect(
          tester.element(videoSurface).read<VideoPlayerCubit>(), same(decoder));

      Future<ByteData?> dispatch(String action, Map<String, int> arguments) =>
          messenger.handlePlatformMessage(
              audioHandler.name,
              audioHandler.codec
                  .encodeMethodCall(MethodCall(action, arguments)),
              (reply) => audioHandler.codec.decodeEnvelope(reply!));

      Future<void> waitWithoutDrawing(
          bool Function() ready, String phase) async {
        for (var attempt = 0; attempt < 20 && !ready(); attempt++) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.idle();
        }
        expect(ready(), isTrue,
            reason: '$phase. Native calls in PiP: $nativeCalls');
      }

      // Desktop tests default to a no-op service; exercise Android's channel.
      AudioServicePlatform.instance = MethodChannelAudioService();
      MediaHandler? handler;
      unawaited(AudioService.init(builder: () => MediaHandler(player))
          .then<void>((value) => handler = value));
      await waitWithoutDrawing(
          () => handler != null, 'Initializing the media handler');
      for (final lifecycle in [
        AppLifecycleState.inactive,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(lifecycle);
        // Native controls must work even when Flutter is not drawing frames.
        for (final action in [
          ('pause', 'pause', <String, int>{}),
          ('play', 'play', <String, int>{}),
          ('seek', 'seekTo', {'position': 17000000}),
        ]) {
          final before = nativeCalls.length;
          bool replied = false;
          unawaited(
              dispatch(action.$1, action.$3).then<void>((_) => replied = true));
          MethodCall? delivered() => nativeCalls
              .skip(before)
              .where((call) => call.method == action.$2)
              .firstOrNull;
          await waitWithoutDrawing(() => replied && delivered() != null,
              '${lifecycle.name} ${action.$1} reply and decoder call');
          if (action.$1 == 'seek') {
            expect(delivered()!.arguments['location'], 17000);
          }
        }
      }
      nativeCalls.clear();
      bool stopReplied = false;
      unawaited(
          dispatch('stop', const {}).then<void>((_) => stopReplied = true));
      // Background Stop must silence audio before any frame, even while the
      // command is waiting for the playback checkpoint to persist.
      await waitWithoutDrawing(
          () => nativeCalls.any((call) => call.method == 'pause'),
          'Stop silencing the decoder');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
      await waitWithoutDrawing(
          () => stopReplied, 'Stop reply after checkpoint');
    });

    test('rejects unsafe external media destinations', () async {
      player.events.clear();
      final failed = player.waitForError();

      cubit.switchVideo(Video(
        videoId: 'unsafe-video',
        hlsUrl: 'http://r1.googlevideo.com/live.m3u8',
        dashUrl: 'https://localhost/manifest.mpd',
        formatStreams: [
          _stream('https://127.0.0.1/video.mp4', '360p'),
          _stream('https://evil.example/video.mp4', '480p'),
          _stream('https://r1.googlevideo.com:444/video.mp4', '720p'),
          _stream('https://googlevideo.com.evil/video.mp4', '1080p'),
          _stream('https://inv.example:444/video.mp4', '1440p'),
          _stream('https://inv.example@evil.example/video.mp4', '2160p'),
        ],
      ));
      await failed;

      expect(controller.sources, hasLength(1));
    });

    test('preserves HLS live and remembered subtitle configuration', () async {
      await settings.setRememberSubtitles(true);
      await settings.setLastSubtitle('English');
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        if (request.url.path.startsWith('/api/v1/transcripts/')) {
          return http.Response('Unavailable', 404);
        }
        return http.Response(
            'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nLive caption\n\n', 200,
            headers: {'content-type': 'text/vtt'});
      });
      addTearDown(client.close);
      service = Service(httpClient: client);
      const expected = 'https://inv.example/live.m3u8?local=true';
      const fallback = 'https://r1.googlevideo.com/live-fallback.mp4';
      const proxiedFallback =
          'https://inv.example/live-fallback.mp4?host=r1.googlevideo.com';
      controller.failingUrls.add(expected);
      final started = controller.waitForSource(expected);

      cubit.switchVideo(Video(
        videoId: 'live-video',
        hlsUrl: 'https://inv.example/live.m3u8',
        liveNow: true,
        formatStreams: [_stream(fallback, '360p')],
        captions: [Caption('English', 'en', '/captions/en.vtt')],
      ));
      await started;

      final source = controller.sources.last;
      expect(source.headers,
          (await db.getCurrentlySelectedServer()).headersForUrl(expected));
      expect(source.videoFormat, BetterPlayerVideoFormat.hls);
      expect(source.liveStream, isTrue);
      expect(requests, isEmpty);
      expect(await source.subtitles!.single.contentLoader!(),
          contains('Live caption'));
      expect(requests.map((request) => request.url.path),
          ['/api/v1/transcripts/live-video', '/captions/en.vtt']);
      expect(
          requests
              .every((request) => request.url.origin == 'https://inv.example'),
          isTrue);
      expect(
          requests.last.url.toString(), 'https://inv.example/captions/en.vtt');
      expect(source.subtitles!.single.selectedByDefault, isTrue);
      expect(source.useAsmsSubtitles, isFalse);
      await controller.waitForSource(proxiedFallback);
      expect(controller.sources.last.subtitles!.single,
          same(source.subtitles!.single));
      expect(
          controller.sources.last.subtitles!.single.selectedByDefault, isTrue);
    });

    test('forwards custom headers only to same-origin media', () async {
      const server = Server(
        url: 'https://inv.example',
        customHeaders: {'X-Proxy-Token': 'service-token'},
      );
      await db.upsertServer(server);
      await db.useServer(server);
      const expected = 'https://inv.example/video.mp4?host=r1.googlevideo.com';
      final started = controller.waitForSource(expected);

      cubit.switchVideo(Video(
        videoId: 'header-video',
        formatStreams: [
          _stream('https://r1.googlevideo.com/video.mp4', '360p'),
        ],
      ));
      await started;

      expect(
        controller.sources.last.headers,
        server.headersForUrl(expected),
      );
    });

    test(
        'subtitle requests retain the protected account context and origin boundary',
        () async {
      const server = Server(
          url: 'https://inv.example',
          id: 'protected-account',
          gatewayEnabled: true,
          customHeaders: {'X-Proxy-Token': 'caption-token'});
      await db.upsertServer(server);
      await db.useServer(server);
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        if (request.url.path.startsWith('/api/v1/transcripts/')) {
          return http.Response('Unavailable', 404);
        }
        return http.Response(
            'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nProtected caption\n\n',
            200,
            headers: {'content-type': 'text/vtt'});
      });
      addTearDown(client.close);
      service = Service(httpClient: client);
      const sourceUrl = 'https://r1.googlevideo.com/captioned.mp4';
      const proxiedSource =
          'https://inv.example/captioned.mp4?host=r1.googlevideo.com';
      final started = controller.waitForSource(proxiedSource);
      cubit.switchVideo(Video(videoId: 'caption-context', formatStreams: [
        _stream(sourceUrl, '360p')
      ], captions: [
        Caption('English', 'en', '/captions/en.vtt'),
        Caption('Untrusted', 'de', 'https://outside.example/captions/de.vtt')
      ]));
      await started;
      final subtitles = controller.sources.last.subtitles!;
      expect(requests, isEmpty);
      expect(await subtitles.first.contentLoader!(),
          contains('Protected caption'));
      expect(
          await subtitles.last.contentLoader!(), contains('Protected caption'));
      expect(requests.map((request) => request.url.path), [
        '/api/v1/transcripts/caption-context',
        '/captions/en.vtt',
        '/api/v1/transcripts/caption-context',
        '/api/v1/captions/caption-context',
      ]);
      final expectedHeaders = server.headersForUrl(server.url)!;
      for (final request in requests) {
        expect(request.url.origin, server.url);
        expect(request.headers['X-Proxy-Token'], 'caption-token');
        expect(request.headers['X-Videre-Gateway-Context'],
            expectedHeaders['X-Videre-Gateway-Context']);
      }
      expect(requests.last.url.queryParameters['label'], 'Untrusted');
      expect(
          controller.sources.last.headers, server.headersForUrl(proxiedSource));
    });

    test('uses quality when optional progressive labels are absent', () async {
      await settings.toggleDash(false);
      const upstream = 'https://r1.googlevideo.com/optional.mp4';
      const expected =
          'https://inv.example/optional.mp4?host=r1.googlevideo.com';
      final started = controller.waitForSource(expected);

      cubit.switchVideo(Video(
        videoId: 'optional-label-video',
        formatStreams: [
          FormatStream(
            upstream,
            '18',
            'video/mp4',
            'medium',
            null,
            null,
            null,
            null,
            null,
          ),
        ],
      ));
      await started;

      expect(controller.sources.last.resolutions, {'medium': expected});
    });

    test('bounds fallback attempts from oversized metadata', () async {
      final urls = [
        for (var index = 0; index < 20; index++)
          'https://r$index.googlevideo.com/video.mp4',
      ];
      final proxiedUrls = [
        for (var index = 0; index < 20; index++)
          'https://inv.example/video.mp4?host=r$index.googlevideo.com',
      ];
      controller.failingUrls.addAll(proxiedUrls);
      player.events.clear();
      final failed = player.waitForError();

      cubit.switchVideo(Video(
        videoId: 'oversized-video',
        formatStreams: [
          for (var index = 0; index < urls.length; index++)
            _stream(urls[index], '${index}p'),
        ],
      ));
      await failed;

      expect(controller.sourceUrls.skip(1), proxiedUrls.reversed.take(10));
    });

    test('keeps duplicate resolution fallbacks selectable', () async {
      await settings.toggleDash(false);
      const preferred =
          'https://inv.example/preferred.mp4?host=r1.googlevideo.com';
      const fallback =
          'https://inv.example/fallback.mp4?host=r1.googlevideo.com';
      controller.failingUrls.add(preferred);
      final started = controller.waitForSource(fallback);

      cubit.switchVideo(Video(
        videoId: 'duplicate-resolution-video',
        formatStreams: [
          _stream('https://r1.googlevideo.com/fallback.mp4', '360p'),
          _stream('https://r1.googlevideo.com/preferred.mp4', '360p'),
        ],
      ));
      await started;
      await controller.waitForIdle();

      expect(controller.sources[controller.sources.length - 2].resolutions,
          {'360p': preferred});
      expect(controller.sources.last.resolutions, {'360p': fallback});
      expect(cubit.getVideoTracks(), ['360p']);
      final sourceCount = controller.sources.length;
      final selected = cubit.waitForSeekCount(cubit.seekPositions.length + 1);
      await cubit.selectVideoTrack(0);
      await selected;
      await controller.waitForIdle();
      expect(controller.sourceUrls.skip(sourceCount), [fallback]);
      expect(controller.sources.last.resolutions, {'360p': fallback});
      expect(cubit.getVideoTracks(), ['360p']);
      expect(cubit.selectedVideoTrack(), 0);
      expect(controller.maxActiveSetups, 1);
      expect(controller.resolutionUrls, isEmpty);
    });

    test('exposes only retained progressive quality tracks', () async {
      const hls = 'https://inv.example/live.m3u8?local=true';
      const dash = 'https://inv.example/manifest-2.mpd?local=true';
      final urls = [
        for (var index = 0; index < 20; index++)
          'https://r$index.googlevideo.com/video.mp4',
      ];
      final proxiedUrls = [
        for (var index = 0; index < 20; index++)
          'https://inv.example/video.mp4?host=r$index.googlevideo.com',
      ];
      final started = controller.waitForSource(hls);

      cubit.switchVideo(Video(
        videoId: 'bounded-quality-video',
        hlsUrl: hls,
        dashUrl: dash,
        formatStreams: [
          for (var index = 0; index < urls.length; index++)
            _stream(urls[index], '${index}p'),
        ],
      ));
      await started;

      expect(cubit.getVideoTracks(), [
        for (var index = 12; index < 20; index++) '${index}p',
      ]);
      final selected = controller.waitForSource(proxiedUrls[12]);
      cubit.selectVideoTrack(0);
      await selected;
      expect(controller.sources.last.url, proxiedUrls[12]);
      expect(cubit.selectedVideoTrack(), 0);
    });

    test('deduplicates fragment variants before falling back', () async {
      const hls = 'https://inv.example/media?local=true#hls';
      controller.failingUrls.add(hls);
      player.events.clear();
      final failed = player.waitForError();

      cubit.switchVideo(Video(
        videoId: 'fragment-video',
        hlsUrl: hls,
        dashUrl: 'https://inv.example/media?local=true#dash',
      ));
      await failed;

      expect(controller.sourceUrls.skip(1), [hls]);
    });

    test('revalidates proxied URLs and preserves repeated query values',
        () async {
      const expected =
          'https://inv.example/video.mp4?sig=one&sig=two&host=googlevideo.com';
      final started = controller.waitForSource(expected);

      cubit.switchVideo(Video(
        videoId: 'proxied-video',
        formatStreams: [
          _stream('http://googlevideo.com/video.mp4?sig=one&sig=two', '360p'),
        ],
      ));
      await started;

      expect(Uri.parse(controller.sources.last.url).queryParametersAll['sig'],
          ['one', 'two']);
      expect(controller.sources.last.headers,
          (await db.getCurrentlySelectedServer()).headersForUrl(expected));
    });

    test('saved legacy use-proxy=false cannot enable direct playback',
        () async {
      await db.saveSetting(SettingsValue(useProxySettingName, 'false'));
      const hls = 'https://inv.example/legacy.m3u8?local=true';
      const progressive =
          'https://inv.example/legacy.mp4?host=r1.googlevideo.com';
      controller.failingUrls.add(hls);
      final started = controller.waitForSource(progressive);

      cubit.switchVideo(Video(
        videoId: 'legacy-proxy-setting',
        hlsUrl: 'https://inv.example/legacy.m3u8?local=false',
        formatStreams: [
          _stream('https://r1.googlevideo.com/legacy.mp4', '360p'),
        ],
      ));
      await started;

      expect(controller.sourceUrls.skip(1), [hls, progressive]);
      expect(
          controller.sources.skip(1).every((source) =>
              Uri.parse(source.url).origin == 'https://inv.example'),
          isTrue);
    });

    test('defers fallback until exception dispatch finishes', () async {
      final fallback = controller.waitForSource(
          'https://inv.example/video.mp4?host=r1.googlevideo.com');
      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.exception));

      expect(controller.sourceUrls,
          ['https://inv.example/manifest.mpd?local=true']);

      await fallback;
      expect(controller.sourceUrls, [
        'https://inv.example/manifest.mpd?local=true',
        'https://inv.example/video.mp4?host=r1.googlevideo.com',
      ]);
    });

    test('close cancels pending fallback and disposes the controller',
        () async {
      expect(controller.listeners, hasLength(1));
      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.exception));
      await cubit.close();
      await _waitForDeferredFallback();

      expect(controller.sourceUrls,
          ['https://inv.example/manifest.mpd?local=true']);
      expect(controller.disposed, isTrue);
      expect(controller.listeners, isEmpty);
      expect(cubit.videoController, isNull);
    });

    test('waits for a failed setup before starting its fallback', () async {
      final slow = controller.hold('https://inv.example/slow.mpd?local=true');
      final slowStarted =
          controller.waitForSource('https://inv.example/slow.mpd?local=true');
      cubit.switchVideo(_videoWithFallback('slow'));
      await slowStarted;

      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.exception));
      final attemptsBeforeFailureCompleted = controller.sources
          .where((source) => source.url.contains('/slow.'))
          .map((source) => source.url)
          .toList();
      final fallback = controller.waitForSource(
          'https://inv.example/slow.mp4?host=r1.googlevideo.com');
      slow.completeError(StateError('Rejected slow source'));
      await fallback;

      expect(attemptsBeforeFailureCompleted,
          ['https://inv.example/slow.mpd?local=true']);
      expect(controller.maxActiveSetups, 1);
      expect(controller.sources.last.url,
          'https://inv.example/slow.mp4?host=r1.googlevideo.com');
    });

    test('keeps an initialized source after an earlier exception', () async {
      final slow = controller.hold('https://inv.example/slow.mpd?local=true');
      final slowStarted =
          controller.waitForSource('https://inv.example/slow.mpd?local=true');
      cubit.switchVideo(_videoWithFallback('slow'));
      await slowStarted;

      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.exception));
      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.initialized));
      final settled = cubit.waitForSeekCount(cubit.seekPositions.length + 1);
      slow.complete();
      await settled;

      expect(
          controller.sources.where((source) =>
              source.url ==
              'https://inv.example/slow.mp4?host=r1.googlevideo.com'),
          isEmpty);
    });

    test('cancels a queued fallback when the source initializes', () async {
      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.exception));
      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.initialized));
      await _waitForDeferredFallback();

      expect(controller.sourceUrls,
          ['https://inv.example/manifest.mpd?local=true']);
    });

    test('keeps an initialized fallback after a duplicate old exception',
        () async {
      final fallback = controller
          .hold('https://inv.example/video.mp4?host=r1.googlevideo.com');
      final fallbackStarted = controller.waitForSource(
          'https://inv.example/video.mp4?host=r1.googlevideo.com');
      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.exception));
      await fallbackStarted;
      expect(controller.sources.last.url,
          'https://inv.example/video.mp4?host=r1.googlevideo.com');

      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.exception));
      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.initialized));
      final settled = cubit.waitForSeekCount(cubit.seekPositions.length + 1);
      fallback.complete();
      await settled;

      expect(controller.sources, hasLength(2));
      expect(player.errorEvents, isEmpty);
    });

    test('ignores a held setup failure after close', () async {
      final fallback = controller
          .hold('https://inv.example/video.mp4?host=r1.googlevideo.com');
      final fallbackStarted = controller.waitForSource(
          'https://inv.example/video.mp4?host=r1.googlevideo.com');
      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.exception));
      await fallbackStarted;
      expect(controller.sources.last.url,
          'https://inv.example/video.mp4?host=r1.googlevideo.com');

      await cubit.close();
      final idle = controller.waitForIdle();
      fallback.completeError(StateError('Late failure'));
      await idle;

      expect(player.errorEvents, isEmpty);
    });

    test('does not change sources after playback initializes', () {
      cubit.onVideoListener(
          BetterPlayerEvent(BetterPlayerEventType.initialized));
      cubit.onVideoListener(BetterPlayerEvent(BetterPlayerEventType.exception));

      expect(controller.sourceUrls,
          ['https://inv.example/manifest.mpd?local=true']);
      expect(player.errorEvents, hasLength(1));
      expect(controller.pauseCalls, 1);
    });

    test('emits one terminal error after every candidate fails', () async {
      final exception = BetterPlayerEvent(BetterPlayerEventType.exception);
      final fallback = controller.waitForSource(
          'https://inv.example/video.mp4?host=r1.googlevideo.com');

      cubit.onVideoListener(exception);
      await fallback;
      final failed = player.waitForError();
      cubit.onVideoListener(exception);
      cubit.onVideoListener(exception);
      await failed;

      expect(controller.sources, hasLength(2));
      expect(player.errorEvents, hasLength(1));
      expect(controller.pauseCalls, 1);
    });

    test('starts a new video without waiting for obsolete setup', () async {
      final oldSetup =
          controller.hold('https://inv.example/slow.mpd?local=true');
      addTearDown(() {
        if (!oldSetup.isCompleted) oldSetup.complete();
      });
      cubit.switchVideo(_videoWithFallback('slow'));
      await controller.waitForSource('https://inv.example/slow.mpd?local=true');

      final replacement = RecordingPlayerController();
      cubit.replacementController = replacement;
      final nextStarted =
          replacement.waitForSource('https://inv.example/next.mpd?local=true');

      cubit.switchVideo(_videoWithFallback('next'));
      await nextStarted;

      expect(oldSetup.isCompleted, isFalse);
      expect(controller.disposed, isTrue);
      expect(controller.listeners, isEmpty);
      expect(
          replacement.sourceUrls, ['https://inv.example/next.mpd?local=true']);
      expect(controller.maxActiveSetups, 1);
      expect(replacement.maxActiveSetups, 1);

      final oldIdle = controller.waitForIdle();
      oldSetup.complete();
      await oldIdle;
      expect(
          replacement.sourceUrls, ['https://inv.example/next.mpd?local=true']);
      expect(player.errorEvents, isEmpty);
    });

    test('ignores a listener captured before switching videos', () async {
      final staleListener = controller.listeners.single;
      final nextStarted =
          controller.waitForSource('https://inv.example/next.mpd?local=true');
      cubit.switchVideo(_videoWithFallback('next'));
      await nextStarted;
      final attemptsAfterSwitch = controller.sources.length;

      staleListener(BetterPlayerEvent(BetterPlayerEventType.exception));

      expect(controller.sources, hasLength(attemptsAfterSwitch));
      expect(controller.sources.last.url,
          'https://inv.example/next.mpd?local=true');
    });

    test('resets fallback attempts when switching videos', () async {
      final exception = BetterPlayerEvent(BetterPlayerEventType.exception);
      final initialFallback = controller.waitForSource(
          'https://inv.example/video.mp4?host=r1.googlevideo.com');
      final initialFallbackSettled =
          cubit.waitForSeekCount(cubit.seekPositions.length + 1);
      cubit.onVideoListener(exception);
      await initialFallback;
      await initialFallbackSettled;

      final next =
          controller.waitForSource('https://inv.example/next.mpd?local=true');
      final nextSettled =
          cubit.waitForSeekCount(cubit.seekPositions.length + 1);
      cubit.switchVideo(_videoWithFallback('next'));
      await next;
      await nextSettled;
      final nextFallback = controller.waitForSource(
          'https://inv.example/next.mp4?host=r1.googlevideo.com');
      cubit.onVideoListener(exception);
      await nextFallback;

      expect(controller.sourceUrls, [
        'https://inv.example/manifest.mpd?local=true',
        'https://inv.example/video.mp4?host=r1.googlevideo.com',
        'https://inv.example/next.mpd?local=true',
        'https://inv.example/next.mp4?host=r1.googlevideo.com',
      ]);
    });

    test('rebuilds source order after toggling DASH preference', () async {
      final rebuilt = controller.waitForSource(
          'https://inv.example/video.mp4?host=r1.googlevideo.com');
      cubit.toggleDash();
      await rebuilt;

      expect(settings.state.useDash, isFalse);
      expect(controller.sourceUrls, [
        'https://inv.example/manifest.mpd?local=true',
        'https://inv.example/video.mp4?host=r1.googlevideo.com',
      ]);
    });

    test('keeps the requested start position when falling back', () async {
      cubit.seekPositions.clear();
      final nextSettled = cubit.waitForSeekCount(1);
      cubit.switchVideo(_videoWithFallback('next'),
          startAt: const Duration(seconds: 42));
      await nextSettled;
      final fallbackSettled = cubit.waitForSeekCount(2);
      cubit.onVideoListener(BetterPlayerEvent(BetterPlayerEventType.exception));
      await fallbackSettled;

      expect(cubit.seekPositions, [
        const Duration(seconds: 42),
        const Duration(seconds: 42),
      ]);
    });

    test('keeps fallback track state after synchronous setup failure',
        () async {
      controller.failingUrls.add('https://inv.example/next.mpd?local=true');
      final fallback = controller.waitForSource(
          'https://inv.example/next.mp4?host=r1.googlevideo.com');

      cubit.switchVideo(_videoWithFallback('next',
          resolution: '640x360', qualityLabel: 'Medium'));
      await fallback;

      expect(controller.sourceUrls, [
        'https://inv.example/manifest.mpd?local=true',
        'https://inv.example/next.mpd?local=true',
        'https://inv.example/next.mp4?host=r1.googlevideo.com',
      ]);
      expect(cubit.state.selectedNonDashTrack, '640x360');
    });

    test('stops the previous source when new metadata has no valid media',
        () async {
      player.events.clear();
      final failed = player.waitForError();
      final instance = await db.getCurrentlySelectedServer();
      cubit.switchVideo(Video(
        videoId: 'invalid-video',
        dashUrl: 'not a URL',
        formatStreams: [],
        playbackConnection: BackendPlayback(instance),
      ));
      await failed;

      expect(controller.pauseCalls, 1);
      expect(player.errorEvents, hasLength(1));
      expect(
          player.errorEvents.single.value,
          isA<RecordingPlaybackFailure>()
              .having((failure) => failure.stage, 'stage',
                  RecordingFailureStage.video)
              .having((failure) => failure.instance, 'instance', instance));
    });

    test('stops an old setup again after invalid replacement metadata',
        () async {
      final fallback = controller
          .hold('https://inv.example/video.mp4?host=r1.googlevideo.com');
      final fallbackStarted = controller.waitForSource(
          'https://inv.example/video.mp4?host=r1.googlevideo.com');
      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.exception));
      await fallbackStarted;

      player.events.clear();
      final failed = player.waitForError();
      cubit.switchVideo(Video(
        videoId: 'invalid-video',
        dashUrl: 'not a URL',
        formatStreams: [],
      ));
      await failed;
      final disposedBeforeCompletion = controller.disposed;

      final idle = controller.waitForIdle();
      fallback.complete();
      await idle;

      expect(disposedBeforeCompletion, isTrue);
      expect(controller.pauseCalls, 0);
      expect(controller.playing, isFalse);
    });

    test('keeps terminal error last when every setup throws', () async {
      controller.failingUrls.addAll({
        'https://inv.example/bad.mpd?local=true',
        'https://inv.example/bad.mp4?host=r1.googlevideo.com',
      });
      player.events.clear();
      final failed = player.waitForError();

      cubit.switchVideo(_videoWithFallback('bad'));
      await failed;

      expect(player.errorEvents, hasLength(1));
      expect(player.events.last.state, MediaState.error);
    });

    test('routes quality tracks through the authenticated instance', () async {
      const authenticatedServer = Server(
        url: 'https://inv.example',
        customHeaders: {'Authorization': 'Basic secret'},
      );
      await db.upsertServer(authenticatedServer);
      await db.useServer(authenticatedServer);
      await settings.toggleDash(false);
      final started = controller.waitForSource('https://inv.example/360.mp4');

      cubit.switchVideo(Video(
        videoId: 'mixed-origin-video',
        formatStreams: [
          _stream('https://r1.googlevideo.com/240.mp4', '240p', itag: '36'),
          _stream('https://inv.example/360.mp4', '360p', itag: '18'),
          _stream('https://outside.example/480.mp4', '480p', itag: '35'),
        ],
      ));
      await started;
      expect(
        controller.sources.last.headers,
        authenticatedServer.headersForUrl('https://inv.example/360.mp4'),
      );
      expect(controller.sources.last.resolutions, {
        '240p': 'https://inv.example/240.mp4?host=r1.googlevideo.com',
        '360p': 'https://inv.example/360.mp4',
      });
    });

    test('omits legacy hd720 from quality choices and fallback sources',
        () async {
      await settings.toggleDash(false);
      const supported = 'https://inv.example/supported.mp4';
      final started = controller.waitForSource(supported);
      cubit.switchVideo(Video(
        videoId: 'legacy-quality',
        formatStreams: [
          _stream(supported, '360p', itag: '18'),
          _stream('https://inv.example/retired-itag.mp4', '720p', itag: '22'),
          _stream('https://inv.example/retired-quality.mp4', 'hd720',
              itag: 'legacy', quality: 'hd720'),
        ],
      ));
      await started;

      expect(cubit.getVideoTracks(), ['360p']);
      expect(controller.sources.last.resolutions, {'360p': supported});
      final failed = player.waitForError();
      controller.dispatch(BetterPlayerEvent(BetterPlayerEventType.exception));
      await failed;
      expect(controller.sourceUrls.where((url) => url.contains('retired')),
          isEmpty);
    });

    test('retains adaptive 720p while omitting the retired progressive stream',
        () async {
      const manifest = 'https://inv.example/adaptive.mpd?local=true';
      controller.adaptiveTracks.add(BetterPlayerAsmsTrack(
          '720', 1280, 720, 2000000, 30, 'avc1', 'video/mp4'));
      final started = controller.waitForSource(manifest);
      cubit.switchVideo(Video(
        videoId: 'adaptive-quality',
        dashUrl: manifest,
        formatStreams: [
          _stream('https://inv.example/retired.mp4', 'hd720',
              itag: '22', quality: 'hd720'),
        ],
      ));
      await started;

      expect(controller.sources.last.videoFormat, BetterPlayerVideoFormat.dash);
      expect(cubit.getVideoTracks().single, startsWith('720p - '));
      expect(controller.sources.last.resolutions, isNull);
    });
  });
}
