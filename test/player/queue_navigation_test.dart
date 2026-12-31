import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:back_button_interceptor/back_button_interceptor.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/download_playback_provenance.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/download_playback_source.dart';
import 'package:clipious/downloads/models/music_download_format.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/music/services/cached_music.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/media_handler.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_catalog_search.dart';
import 'package:clipious/music/services/invidious_music_catalog_service.dart';
import 'package:clipious/music/services/local_music_library.dart';
import 'package:clipious/music/services/music_local_source.dart';
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/models/music_mix.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/models/music_card_origin.dart';
import 'package:clipious/music/views/components/music_card_playback.dart'
    show musicCardOccurrence;
import 'package:clipious/music/models/song_transition.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_prefetch_network_policy.dart';
import 'package:clipious/music/services/music_queue_preparation.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/settings/models/music_unavailable_song_action.dart';
import 'package:clipious/player/audio_playback_sources.dart';
import 'package:clipious/player/models/manual_music_preparation.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_queue_shuffle.dart';
import 'package:clipious/player/models/music_playback_trace.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/models/playback_session_persistence.dart';
import 'package:clipious/player/states/tv_player_controls.dart';
import 'package:clipious/player/models/playback_session.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/player/models/sleep_timer.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/music_skip_notice.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/playlists/services/playlist_load_session.dart';
import 'package:clipious/recommendations/music_playlist_recommendation_exclusions.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/request_cookies.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/views/components/add_to_queue_button.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart'
    show
        AppLifecycleState,
        FilledButton,
        GestureDetector,
        HitTestBehavior,
        IconButton,
        MaterialApp,
        Scaffold,
        Stack;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart' show BlocProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart'
    show PlayerException, ProgressiveAudioSource;

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';
import '../music/music_recommendation_playability_fixture.dart';
import '../podcasts/fake_podcast_player.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/player/models/music_startup_priority.dart';

import 'held_music_preparer.dart';

class _LookupPlayer extends TestPlayerCubit {
  _LookupPlayer(super.initialState, super.settings);

  void replace(List<Video> rows) => emit(state.copyWith(videos: rows));
}

class _ArtworkFailurePlayer extends TestPlayerCubit {
  _ArtworkFailurePlayer(super.initialState, super.settings);

  @override
  Future<MediaItem?> getMediaItem(int index) async =>
      throw const FileSystemException('Artwork unavailable');
}

class _SessionPlayer extends PlayerCubit {
  _SessionPlayer(super.initialState, super.settings,
      {super.musicPrefetchNetworkPolicy, super.playbackRecoveryDelay});

  bool engineOwned = false;

  @override
  bool get ownsAudioDecoder => engineOwned || super.ownsAudioDecoder;

  @override
  Future<void> onReady() async {}
}

class _PodcastQueuePlayer extends TestPlayerCubit {
  _PodcastQueuePlayer(super.initialState, super.settings, this.activePodcast);

  @override
  final FakePodcastPlayer activePodcast;
}

class _DelayedMediaItemPlayer extends _SessionPlayer {
  _DelayedMediaItemPlayer(super.initialState, super.settings);

  final itemReady = Completer<void>();
  final publishItem = Completer<void>();

  @override
  Future<MediaItem?> getMediaItem(int index) async {
    final item = await super.getMediaItem(index);
    itemReady.complete();
    await publishItem.future;
    return item;
  }
}

class _PendingMetadataService extends Service {
  final started = Completer<void>();
  final response = Completer<Video>();

  @override
  Future<Video> getMusicVideo(String videoId,
          {Server? serverOverride,
          void Function(BackendPlayback request)? onBackendRequest,
          VideoLoadObserver? loadObserver}) =>
      getVideo(videoId,
          serverOverride: serverOverride,
          onBackendRequest: onBackendRequest,
          loadObserver: loadObserver);

  @override
  Future<Video> getVideo(String videoId,
      {Server? serverOverride,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) {
    started.complete();
    return response.future;
  }
}

class _AdjacentService extends Service {
  final requests = <String>[];
  final blocked = <String, Completer<void>>{};
  final sources = <String, Object>{};
  final failures = <String, Object>{};
  void Function()? onRequest;

  @override
  Future<Video> getMusicVideo(String videoId,
      {Server? serverOverride,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) async {
    requests.add(videoId);
    onRequest?.call();
    final connection = BackendPlayback(
        serverOverride ?? await db.getCurrentlySelectedServer(),
        backendRetries: PlaybackInstanceFallback.backendRetries(db));
    await blocked[videoId]?.future;
    if (failures[videoId] case final error?) throw error;
    final source = sources[videoId] = Object();
    return Video(
        videoId: videoId,
        title: videoId,
        formatStreams: const [],
        adaptiveFormats: const [],
        playbackConnection: connection,
        playbackSourceId: source);
  }

  @override
  Future<bool> isLoggedIn() async => false;
}

class _ScopedAdjacentService extends _AdjacentService {
  @override
  Future<Video> getActivityVideo(String videoId, ActivityInstanceRoute route,
          {void Function(BackendPlayback)? onBackendRequest,
          VideoLoadObserver? loadObserver}) =>
      getMusicVideo(videoId, serverOverride: route.primary);
}

class _MixRefillCatalog extends MusicCatalogService {
  final requested = Completer<(String, Video, Set<String>)>();
  final page = Completer<List<MusicTrack>>();

  @override
  Future<List<MusicTrack>> getRelatedToSong(Video seed,
      {required bool Function() isCurrent,
      bool includePlaybackWindow = false,
      Set<String> excludeVideoIds = const {},
      void Function()? onInstanceFailure,
      void Function(List<MusicTrack>)? onPartialResults,
      void Function()? onProgress}) {
    requested.complete(('', seed, excludeVideoIds));
    return page.future;
  }

  @override
  Future<List<MusicTrack>> getSongRadioArtistSongs(String artistId,
      {required Video seed,
      required Set<String> excludeVideoIds,
      required bool Function() isCurrent,
      required void Function() onInstanceFailure,
      void Function(List<MusicTrack>)? onPartialResults,
      void Function()? onProgress}) {
    requested.complete((artistId, seed, excludeVideoIds));
    return page.future;
  }
}

class _HeldRollingLookup extends _AdjacentService {
  final started = Completer<void>();
  final finish = Completer<void>();
  final Object? failure;
  final bool succeeds;
  bool Function()? isCurrent;
  bool aborted = false;

  _HeldRollingLookup({this.failure, this.succeeds = false});

  @override
  Future<Video> getCatalogSongVideo(
      String id,
      Server server,
      VideoLoadObserver? observer,
      Future<void> Function() beforeRequest) async {
    await beforeRequest();
    requests.add(id);
    isCurrent = observer?.isCurrent;
    final cancellation = HttpRequestCancellation.current!;
    final cancelled = Completer<void>();
    final detach = cancellation.onCancel(() {
      aborted = true;
      cancelled.complete();
    });
    started.complete();
    try {
      await Future.any([finish.future, cancelled.future]);
      cancellation.throwIfCancelled();
      if (!succeeds) throw failure ?? StateError('Rolling lookup failed.');
      return Video(
          videoId: id,
          title: id,
          adaptiveFormats: [],
          formatStreams: [],
          playbackConnection: BackendPlayback(server),
          playbackSourceId: sources[id] = Object());
    } finally {
      detach();
    }
  }
}

class _ReusedSongService extends _AdjacentService {
  final refreshed = <String>[];
  final offers = <bool>[];
  bool preparedDetails = false;

  @override
  Future<Video> getMusicVideo(String videoId,
      {Server? serverOverride,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) async {
    final original = await super.getMusicVideo(videoId,
        serverOverride: serverOverride, loadObserver: loadObserver);
    if (videoId != 'new') return original;
    final offered = loadObserver?.usePreparedMusic == true;
    offers.add(offered);
    return offered && preparedDetails
        ? original.copyWith(playbackSourceId: PreparedMusicSource())
        : original;
  }

  @override
  Future<Video> refreshPlaybackVideo(Video video,
      {required bool Function() isCurrent}) async {
    expect(isCurrent(), isTrue);
    refreshed.add(video.videoId);
    return video.copyWith(playbackSourceId: Object());
  }
}

class _RateLimitedPreparationService extends _AdjacentService {
  final DateTime? Function() deadline;
  _RateLimitedPreparationService(this.deadline);

  @override
  Future<Video> getCatalogSongVideo(
      String id,
      Server server,
      VideoLoadObserver? observer,
      Future<void> Function() beforeRequest) async {
    await beforeRequest();
    requests.add(id);
    throw NerdVpnAccessRequired('rateLimited', retryAt: deadline());
  }
}

class _MatchedUploadCatalog extends MusicCatalogService {
  final Video upload;
  bool available = true;
  Completer<void>? pending;
  final requests = <(Video, Server?)>[];
  final savedRequests = <(Video, Server)>[];
  _MatchedUploadCatalog(this.upload);

  @override
  Future<MusicAlternateUploadResult> prepareSavedSong(Video original,
      {required Server expectedServer,
      required bool Function() isCurrent}) async {
    expect(isCurrent(), isTrue);
    savedRequests.add((original, expectedServer));
    return MusicAlternateUploadResult(MusicAlternateUploadStatus.ready,
        automatic: upload);
  }

  @override
  Future<MusicAlternateUploadResult> prepareAlternateUpload(Video original,
      {required bool Function() isCurrent, Server? expectedServer}) async {
    requests.add((original, expectedServer));
    await pending?.future;
    if (!available) {
      return const MusicAlternateUploadResult(
          MusicAlternateUploadStatus.exhausted);
    }
    return MusicAlternateUploadResult(MusicAlternateUploadStatus.ready,
        automatic: upload);
  }
}

class _RefreshOpeningService extends _AdjacentService {
  final Video Function(String) fresh;
  _RefreshOpeningService(this.fresh);

  @override
  Future<Video> getActivityVideo(String videoId, ActivityInstanceRoute route,
      {void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) async {
    requests.add(videoId);
    return fresh(videoId);
  }

  @override
  Future<Video> getCatalogSongVideo(
      String id,
      Server server,
      VideoLoadObserver? observer,
      Future<void> Function() beforeRequest) async {
    await beforeRequest();
    requests.add(id);
    return fresh(id);
  }
}

class _SlowRadioCatalog extends MusicCatalogService {
  _SlowRadioCatalog(this.seedId);

  final String seedId;
  final related = Completer<List<MusicTrack>>();
  final supplement = Completer<List<MusicTrack>>();
  final relatedStarted = Completer<void>();
  final supplementStarted = <Completer<void>>[
    Completer<void>(),
    Completer<void>()
  ];
  bool Function()? supplementCurrent;
  void Function()? supplementProgress;
  void Function(List<MusicTrack>)? supplementPartial;
  int _supplements = 0;

  @override
  Future<List<MusicTrack>> getRelatedToSong(Video seed,
      {Set<String> excludeVideoIds = const {},
      bool includePlaybackWindow = false,
      bool Function()? isCurrent,
      void Function()? onInstanceFailure,
      void Function(List<MusicTrack>)? onPartialResults,
      void Function()? onProgress}) async {
    if (seed.videoId != seedId) return const [];
    if (!relatedStarted.isCompleted) relatedStarted.complete();
    return related.future;
  }

  @override
  Future<List<MusicTrack>> getSongRadioArtistSongs(String artistId,
      {required Video seed,
      Set<String> excludeVideoIds = const {},
      bool Function()? isCurrent,
      void Function()? onInstanceFailure,
      void Function(List<MusicTrack>)? onPartialResults,
      void Function()? onProgress}) async {
    if (seed.videoId != seedId) return const [];
    supplementCurrent = isCurrent;
    supplementProgress = onProgress;
    supplementPartial = onPartialResults;
    if (_supplements < supplementStarted.length) {
      supplementStarted[_supplements++].complete();
    }
    return supplement.future;
  }
}

class _RadioTestTimer implements Timer {
  final void Function() callback;

  _RadioTestTimer(this.callback);

  @override
  bool isActive = true;

  @override
  int tick = 0;

  @override
  void cancel() => isActive = false;

  void fire() {
    if (!isActive) return;
    isActive = false;
    tick++;
    callback();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late PlayerCubit player;
  late MediaHandler handler;
  const videos = [
    Video(videoId: 'a', formatStreams: [], adaptiveFormats: []),
    Video(videoId: 'b', formatStreams: [], adaptiveFormats: []),
    Video(videoId: 'c', formatStreams: [], adaptiveFormats: []),
  ];

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    usePlayableMusicFixtures(db);
    const server = Server(url: 'https://instance.example');
    await db.upsertServer(server);
    await db.useServer(server);
    await db.saveSetting(
        SettingsValue(SponsorSegmentType.sponsor.settingsName(), 'false'));
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    player = TestPlayerCubit(PlayerState.init(null), settings);
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = handler = MediaHandler(player);
    await player.playVideo(videos);
  });

  tearDown(() async {
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
  });

  group('catalog song source', () {
    const song = Video(
        videoId: 'song1234567',
        title: 'Night Drive',
        isListed: true,
        lengthSeconds: 180,
        musicMetadata: MusicMetadata(title: 'Night Drive', artist: 'Band'));
    const channel = MethodChannel('com.github.dvbeckwitt.videre/local_music');
    const folder = 'content://media/tree/music';
    final library = LocalMusicLibrary.instance;
    late Service previous;
    late bool offerAudio;
    final requests = <String>[];

    setUp(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      previous = service;
      offerAudio = true;
      requests.clear();
      await db.saveSetting(SettingsValue(
          SponsorSegmentType.musicOffTopic.settingsName(), 'false'));
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
          channel,
          (call) async => switch (call.method) {
                'pickFolder' || 'getFolder' => {'uri': folder, 'name': 'Music'},
                'listTracks' => [
                    {
                      'uri': '$folder/document/song',
                      'title': 'Night Drive',
                      'artist': 'Band',
                      'durationMs': 180000
                    }
                  ],
                'forgetFolder' => null,
                _ => throw UnimplementedError(call.method),
              });
      expect(await library.chooseFolder(), isTrue);
      final client = MockClient((request) async {
        requests.add(request.url.path);
        return http.Response(
            jsonEncode({
              'videoId': song.videoId,
              'title': song.title,
              'isListed': true,
              'lengthSeconds': 180,
              'adaptiveFormats': [
                if (offerAudio)
                  {
                    'itag': '140',
                    'type': 'audio/mp4',
                    'encoding': 'aac',
                    'container': 'm4a',
                    'bitrate': '72000',
                    'clen': '10000',
                    'lmt': '1796000000000',
                    'projectionType': 'RECTANGULAR',
                    'url':
                        '${request.url.origin}/videoplayback?id=${song.videoId}&itag=140',
                  }
              ],
              'formatStreams': [],
              'captions': []
            }),
            200,
            headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      service = Service(httpClient: client);
    });

    tearDown(() async {
      await library.disable();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      service = previous;
      debugDefaultTargetPlatformOverride = null;
    });

    test(
        'a catalog tap prefers a device file and remembers server per song and profile',
        () async {
      Future<void> select() =>
          player.playVideo([song, videos.last], audio: true, fromMusic: true);
      await select();
      final occurrence = player.state.currentQueueId;
      final remaining = player.state.playQueue.toList();
      expect(player.state.currentlyPlaying?.playbackSourceId,
          isA<MatchedMusicFile>());
      expect(player.preferServerForCurrentMusic, isFalse);
      expect(requests, isEmpty);
      expect(await player.setPreferServerForCurrentMusic(true), isTrue);
      expect(player.state.currentQueueId, occurrence);
      expect(player.state.playQueue, remaining);
      expect(player.preferServerForCurrentMusic, isTrue);
      expect(player.state.currentlyPlaying?.downloadPlaybackOnly, isFalse);
      expect(requests, ['/api/v1/videos/${song.videoId}']);
      final other = await db.createProfile('Other listener');
      expect(musicPrefersServer(db.forProfile(other.id), song), isFalse);
      expect(musicPrefersServer(db, song.copyWith(videoId: 'other')), isFalse);
      await player.playVideo(videos);
      expect(player.preferServerForCurrentMusic, isNull);
      await select();
      expect(player.preferServerForCurrentMusic, isTrue);
      expect(player.state.currentlyPlaying?.downloadPlaybackOnly, isFalse);
      final beforeUndo = requests.length;
      expect(await player.setPreferServerForCurrentMusic(false), isTrue);
      expect(player.state.currentlyPlaying?.playbackSourceId,
          isA<MatchedMusicFile>());
      expect(musicPrefersServer(db, song), isFalse);
      expect(requests, hasLength(beforeUndo));
    });

    test('empty server audio leaves a working file and preference intact',
        () async {
      offerAudio = false;
      await player.playVideo([song], audio: true, fromMusic: true);
      final playing = player.state.currentlyPlaying;
      expect(playing?.playbackSourceId, isA<MatchedMusicFile>());
      expect(await player.setPreferServerForCurrentMusic(true), isFalse);
      expect(player.state.currentlyPlaying, same(playing));
      expect(musicPrefersServer(db, song), isFalse);
    });

    test('a title without duration waits for verified metadata before matching',
        () async {
      await player.playVideo([song.copyWith(lengthSeconds: null)],
          audio: true, fromMusic: true);
      expect(requests, ['/api/v1/videos/${song.videoId}']);
      expect(player.state.currentlyPlaying?.playbackSourceId,
          isA<MatchedMusicFile>());
    });

    test('an unrelated incomplete shared download does not veto a local file',
        () async {
      await db.upsertDownload(const DownloadedVideo(
          videoId: 'anotherId01',
          title: 'Other',
          audioOnly: true,
          storageUri: 'content://other/document/partial',
          folderUri: 'content://other/tree/music',
          lengthSeconds: 240,
          quality: 'audio'));
      await player.playVideo([song], audio: true, fromMusic: true);
      expect(player.state.currentlyPlaying?.playbackSourceId,
          isA<MatchedMusicFile>());
      expect(requests, isEmpty);
    });

    test('an unavailable server leaves the local choice intact', () async {
      final catalog = _AdjacentService()
        ..failures[song.videoId] = StateError('offline');
      service = catalog;
      await player.playVideo([song], audio: true, fromMusic: true);
      final original = player.state.currentlyPlaying;
      expect(player.preferServerForCurrentMusic, isFalse);
      expect(await player.setPreferServerForCurrentMusic(true), isFalse);
      expect(catalog.requests, [song.videoId]);
      expect(player.state.currentlyPlaying, same(original));
      expect(musicPrefersServer(db, song), isFalse);
      await Future<void>.microtask(() {});
      expect(MusicStartupPriority.active.value, isFalse);
    });

    test('a vanished file gets its first network request without retry delay',
        () async {
      await player.close();
      final delays = <Duration>[];
      player = _SessionPlayer(PlayerState.init(null), settings,
          playbackRecoveryDelay: (delay) async => delays.add(delay));
      player.audioSession = await AudioSession.instance;
      app_main.mediaHandler = handler = MediaHandler(player);
      await PlaybackInstanceFallback.saveBackendRetries(db, 0);
      await player.playVideo([song], audio: true, fromMusic: true);
      final local = player.state.currentlyPlaying!;
      expect(local.playbackSourceId, isA<MatchedMusicFile>());
      expect(requests, isEmpty);
      final remote =
          await player.refreshCurrentPlayback(local, isCurrent: () => true);
      expect(delays, isEmpty);
      expect(requests, ['/api/v1/videos/${song.videoId}']);
      expect(remote?.downloadPlaybackOnly, isFalse);
      expect(remote?.musicMetadata, song.musicMetadata);
      expect(player.state.currentQueueId, playbackQueueId(local));
    });

    test('an incomplete audio download leaves an independent file available',
        () async {
      await db.upsertDownload(const DownloadedVideo(
          videoId: 'song1234567',
          title: 'Night Drive',
          audioOnly: true,
          downloadFailed: true,
          lengthSeconds: 180,
          quality: 'audio'));
      await player.playVideo([song], audio: true, fromMusic: true);
      expect(player.state.currentlyPlaying?.playbackSourceId,
          isA<MatchedMusicFile>());
      expect(requests, isEmpty);
    });

    test('a video-only download does not hide a separately indexed song',
        () async {
      await db.upsertDownload(const DownloadedVideo(
          videoId: 'song1234567',
          title: 'Night Drive',
          downloadComplete: true,
          lengthSeconds: 180,
          quality: '720p'));
      await player.playVideo([song], audio: true, fromMusic: true);
      expect(player.state.currentlyPlaying?.playbackSourceId,
          isA<MatchedMusicFile>());
      expect(requests, isEmpty);
    });

    test('a standby match keeps its decoder identity when the queue advances',
        () async {
      await player.close();
      final policy = MusicPrefetchNetworkPolicy()
        ..value = MusicPrefetchAdmission.allowed;
      player = _SessionPlayer(PlayerState.init(null), settings,
          musicPrefetchNetworkPolicy: policy);
      player.audioSession = await AudioSession.instance;
      app_main.mediaHandler = handler = MediaHandler(player);
      final first = videos.first.copyWith(
          playbackConnection:
              BackendPlayback(await db.getCurrentlySelectedServer()),
          musicMetadata: const MusicMetadata(title: 'First', artist: 'Artist'));
      final ready = Completer<Video>();
      void remember(List<IdedVideo> items) {
        for (final candidate in items.whereType<Video>()) {
          if (candidate.videoId == song.videoId && !ready.isCompleted) {
            ready.complete(candidate);
          }
        }
      }

      player.addAdjacentMusicListener(remember);
      addTearDown(() => player.removeAdjacentMusicListener(remember));
      await player.playVideo([first, song], audio: true, fromMusic: true);
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      player.confirmMusicStartup(player.state.currentlyPlaying!,
          generation: player.backendPlaybackGeneration);
      final staged = await ready.future.timeout(const Duration(seconds: 3));
      expect(staged.playbackSourceId, isA<MatchedMusicFile>());
      final advanced =
          player.stream.firstWhere((s) => s.currentQueueId == song.videoId);
      player.playNext();
      final active = (await advanced.timeout(const Duration(seconds: 3)))
          .currentlyPlaying!;
      expect(active.playbackSourceId, same(staged.playbackSourceId));
      expect(active.playbackConnection, same(staged.playbackConnection));
      expect(requests, isEmpty);
    });

    test('an unverified shared download cannot be adopted by title', () async {
      await db.upsertDownload(const DownloadedVideo(
          videoId: 'anotherId01',
          title: 'Night Drive',
          audioOnly: true,
          downloadComplete: true,
          folderUri: 'content://other/tree/downloads',
          storageUri: 'content://other/document/song',
          lengthSeconds: 180,
          quality: 'audio'));
      await player.playVideo([song], audio: true, fromMusic: true);
      expect(player.state.currentlyPlaying?.downloadPlaybackOnly, isFalse);
      expect(player.preferServerForCurrentMusic, isNull);
      expect(requests, ['/api/v1/videos/${song.videoId}']);
    });

    test('a late server choice cannot replace a newer song', () async {
      final pending = _PendingMetadataService();
      service = pending;
      await player.playVideo([song], audio: true, fromMusic: true);
      final change = player.setPreferServerForCurrentMusic(true);
      await pending.started.future.timeout(const Duration(seconds: 3));
      await player.playVideo(videos);
      pending.response.complete(song);
      expect(await change, isFalse);
      expect(player.state.currentQueueId, 'a');
      expect(musicPrefersServer(db, song), isFalse);
    });
  });

  Future<void> mountQueueButton(WidgetTester tester, List<Video> choices,
      {VoidCallback? onMenuAdded}) async {
    await tester.pumpWidget(BlocProvider<PlayerCubit>.value(
        value: player,
        child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
                body: AddToQueueButton(
                    videos: choices, onMenuAdded: onMenuAdded)))));
  }

  Future<void> tapQueueButton(WidgetTester tester, Finder button) async {
    await tester.runAsync(() async {
      await tester.tap(button);
      await PlaybackSessionPersistence.pendingWrites;
    });
    await tester.pump();
  }

  bool canAdd(WidgetTester tester) =>
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed != null;

  testWidgets(
      'Watch queue button allows a separate occurrence of the playing Music upload',
      (tester) async {
    const watch = Video(videoId: 'shared-song');
    await tester.runAsync(() => player.playVideo(const [
          Video(
              videoId: 'shared-song',
              musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist'))
        ], audio: true, fromMusic: true));
    await mountQueueButton(tester, const [watch]);
    expect(canAdd(tester), isTrue);
    await tapQueueButton(tester, find.byType(FilledButton));
    expect(canAdd(tester), isFalse);
    expect(player.state.videos.map(playbackQueueId).toSet(), hasLength(2));
    expect(player.state.playQueue, [playbackQueueId(player.state.videos.last)]);
  });

  testWidgets('Watch queue button disables duplicate and filtered batches',
      (tester) async {
    const filtered = Video(videoId: 'hidden', filtered: true);
    await mountQueueButton(tester, videos);
    expect(canAdd(tester), isFalse);
    await mountQueueButton(tester, const [filtered]);
    expect(canAdd(tester), isFalse);
    const hidden = Video(videoId: 'excluded', filterHide: true);
    await mountQueueButton(tester, const [hidden]);
    expect(canAdd(tester), isFalse);
    const fresh = Video(videoId: 'new');
    await mountQueueButton(tester, [...videos, filtered, hidden, fresh, fresh]);
    expect(canAdd(tester), isTrue);
    await tapQueueButton(tester, find.byType(FilledButton));
    expect(canAdd(tester), isFalse);
    expect(player.state.videos.map((v) => v.videoId), ['a', 'b', 'c', 'new']);
  });

  testWidgets('Watch queue button only confirms a real menu addition',
      (tester) async {
    var additions = 0;
    await mountQueueButton(tester, const [Video(videoId: 'new')],
        onMenuAdded: () => additions++);
    final button = find.byType(IconButton);
    final press = tester.widget<IconButton>(button).onPressed!;
    await tapQueueButton(tester, button);
    expect(tester.widget<IconButton>(button).onPressed, isNull);
    press();
    expect(additions, 1);
    expect(player.state.playQueue, ['b', 'c', 'new']);
  });

  test('Android repeat and shuffle commands update the active queue', () async {
    await handler.setRepeatMode(AudioServiceRepeatMode.one);
    expect(settings.state.playerRepeatMode, PlayerRepeat.repeatOne);
    await handler.setRepeatMode(AudioServiceRepeatMode.group);
    expect(settings.state.playerRepeatMode, PlayerRepeat.repeatOne);
    await handler.setRepeatMode(AudioServiceRepeatMode.all);
    expect(settings.state.playerRepeatMode, PlayerRepeat.repeatAll);
    await handler.setRepeatMode(AudioServiceRepeatMode.none);
    expect(settings.state.playerRepeatMode, PlayerRepeat.noRepeat);

    await handler.setShuffleMode(AudioServiceShuffleMode.all);
    expect(settings.state.playerShuffleMode, isTrue);
    final shuffled = player.state.playQueue;
    await handler.setShuffleMode(AudioServiceShuffleMode.all);
    await handler.setShuffleMode(AudioServiceShuffleMode.group);
    expect(player.state.playQueue, same(shuffled));
    expect(settings.state.playerShuffleMode, isTrue);
    player.playVideoNext(videos.last);
    expect(player.state.playQueue.toList(), ['c', 'b']);
    await handler.setShuffleMode(AudioServiceShuffleMode.none);
    expect(settings.state.playerShuffleMode, isFalse);
    expect(player.state.playQueue.toList(), ['b', 'c']);
    expect(player.state.currentQueueId, 'a');
    await Future.wait([
      handler.setShuffleMode(AudioServiceShuffleMode.all),
      handler.setShuffleMode(AudioServiceShuffleMode.none),
    ]);
    expect(settings.state.playerShuffleMode, isFalse);
    expect(player.state.playQueue.toList(), ['b', 'c']);
  });

  test('shuffle taps and Android commands share the current queue order',
      () async {
    await Future.wait([
      handler.setShuffleMode(AudioServiceShuffleMode.all),
      player.toggleQueueShuffle(),
    ]);
    expect(settings.state.playerShuffleMode, isFalse);
    expect(player.state.playQueue.toList(), ['b', 'c']);
    await Future.wait([
      player.toggleQueueShuffle(),
      handler.setShuffleMode(AudioServiceShuffleMode.none),
    ]);
    expect(settings.state.playerShuffleMode, isFalse);
    expect(player.state.currentQueueId, 'a');
    expect(player.state.playQueue.toList(), ['b', 'c']);
  });

  test('Android session reflects queue modes while paused and after Play',
      () async {
    final playing = _SessionPlayer(PlayerState.init(null), settings);
    playing.audioSession = await AudioSession.instance;
    final session = app_main.mediaHandler = MediaHandler(playing);
    try {
      await playing.playVideo(videos);
      playing.setEvent(const MediaEvent(
          state: MediaState.pause, type: MediaEventType.pause));
      await settings.setRepeatMode(PlayerRepeat.repeatAll);
      await settings.setShuffle(true);
      await Future<void>.delayed(Duration.zero);
      expect(
          session.playbackState.value.repeatMode, AudioServiceRepeatMode.all);
      expect(
          session.playbackState.value.shuffleMode, AudioServiceShuffleMode.all);
      expect(session.playbackState.value.playing, isFalse);
      expect(session.playbackState.value.systemActions,
          containsAll([MediaAction.setRepeatMode, MediaAction.setShuffleMode]));
      playing.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      expect(
          session.playbackState.value.repeatMode, AudioServiceRepeatMode.all);
      expect(
          session.playbackState.value.shuffleMode, AudioServiceShuffleMode.all);
    } finally {
      await playing.close();
    }
  });

  test('progress publishes the event and position in one state', () async {
    const buffered = Duration(seconds: 24);
    player.setEvent(const MediaEvent(
        state: MediaState.playing,
        type: MediaEventType.bufferChanged,
        value: buffered));
    final updates = <PlayerState>[];
    final subscription = player.stream.listen(updates.add);
    addTearDown(subscription.cancel);
    for (var second = 1; second <= 6; second++) {
      player.setEvent(MediaEvent(
          state: MediaState.playing,
          type: MediaEventType.progress,
          value: Duration(seconds: second)));
    }
    await Future<void>.delayed(Duration.zero);
    expect(updates, hasLength(6));
    for (final (index, state) in updates.indexed) {
      expect(state.position, Duration(seconds: index + 1));
      expect(state.mediaEvent.value, state.position);
      expect(state.bufferedPosition, buffered);
    }
  });

  test('Android publishes the current buffer across pause and source changes',
      () async {
    final playing = _SessionPlayer(PlayerState.init(null), settings);
    playing.audioSession = await AudioSession.instance;
    final session = app_main.mediaHandler = MediaHandler(playing);
    addTearDown(playing.close);
    const buffered = Duration(seconds: 24);
    const update = MediaEvent(
        state: MediaState.playing,
        type: MediaEventType.bufferChanged,
        value: buffered);
    const paused =
        MediaEvent(state: MediaState.pause, type: MediaEventType.pause);
    await playing.playVideo(videos);
    playing.setEvent(update);
    expect(session.playbackState.value.bufferedPosition, buffered);
    expect(playing.state.bufferedPosition, buffered);
    playing.setEvent(paused);
    expect(session.playbackState.value.bufferedPosition, buffered);
    expect(session.playbackState.value.playing, isFalse);
    playing.setEvent(const MediaEvent(state: MediaState.loading));
    expect(session.playbackState.value.bufferedPosition, Duration.zero);
    playing.setEvent(update);
    await playing.skipToVideo(1);
    expect(playing.state.currentlyPlaying?.videoId, 'b');
    playing.setEvent(paused);
    expect(session.playbackState.value.bufferedPosition, Duration.zero);
    expect(playing.state.bufferedPosition, Duration.zero);
  });

  const requestAlbumSong = Video(
    videoId: 'albumSong',
    musicMetadata: MusicMetadata(title: 'Album song', artist: 'Artist'),
    formatStreams: [],
    adaptiveFormats: [],
  );
  const requestAlbumCloser = Video(
    videoId: 'albumCloser',
    musicMetadata: MusicMetadata(title: 'Closer', artist: 'Artist'),
    formatStreams: [],
    adaptiveFormats: [],
  );
  const requestedSong = Video(
    videoId: 'requestedSong',
    musicMetadata: MusicMetadata(title: 'Requested song', artist: 'Guest'),
    formatStreams: [],
    adaptiveFormats: [],
  );

  test('requests play in order and return to the same album occurrence',
      () async {
    final previousService = service;
    service = _AdjacentService();
    addTearDown(() => service = previousService);
    final source = PlaylistReference(
      kind: PlaylistSourceKind.local,
      playlistId: 'local:queue-taste',
      profileId: db.profileId,
    );
    await player.playVideo(
        [requestAlbumSong, requestAlbumSong, requestAlbumCloser],
        startIndex: 1,
        queueTitle: 'Album',
        fromMusic: true,
        recommendationSource: source);
    const position = Duration(milliseconds: 24321);
    await player.onProgress(position);
    final albumId = player.state.currentQueueId;
    final played = List.of(player.state.playedVideos);
    final next = player.state.playQueue.toList();

    expect(
        player.addMusicRequest(player.state.currentlyPlaying!,
            inheritCurrentRecommendationSource: true),
        isTrue);
    expect(player.addMusicRequest(requestedSong, recommendationSource: source),
        isTrue);
    expect(player.addMusicRequest(requestedSong), isTrue);
    final requests = player.musicRequests.map(playbackQueueId).toList();
    expect(requests.toSet(), hasLength(3));
    expect(requests, isNot(contains(albumId)));
    expect(player.state.currentQueueId, albumId);
    expect(player.state.playQueue.toList(), next);

    expect(await player.playMusicRequests(), isTrue);
    expect(player.state.currentQueueId, requests[0]);
    expect(player.captureMusicPlaybackCheckpoint()?.musicRecommendationSources,
        {requests[0]: musicPlaylistRecommendationKey(source)});
    expect(player.hasMusicRequestSuccessor, isTrue);

    final second = player.stream
        .firstWhere((state) => state.currentQueueId == requests[1]);
    player.setEvent(
        const MediaEvent(state: MediaState.playing, type: MediaEventType.play));
    player.setEvent(const MediaEvent(state: MediaState.completed));
    await second.timeout(const Duration(seconds: 2));
    expect(player.captureMusicPlaybackCheckpoint()?.musicRecommendationSources,
        {requests[1]: musicPlaylistRecommendationKey(source)});

    final third = player.stream
        .firstWhere((state) => state.currentQueueId == requests[2]);
    await handler.skipToNext();
    await third.timeout(const Duration(seconds: 2));
    expect(player.captureMusicPlaybackCheckpoint()?.musicRecommendationSources,
        isEmpty);

    final returned =
        player.stream.firstWhere((state) => state.currentQueueId == albumId);
    player.setEvent(
        const MediaEvent(state: MediaState.playing, type: MediaEventType.play));
    player.setEvent(const MediaEvent(state: MediaState.completed));
    await returned.timeout(const Duration(seconds: 2));
    expect(player.state.position, position);
    expect(player.state.playedVideos, played);
    expect(player.state.playQueue.toList(), next);
    expect(player.musicQueueTitle, 'Album');
    expect(player.musicRequests, isEmpty);
    expect(player.playingMusicRequests, isFalse);
  });

  test('a resumed request retains its separate order and return checkpoint',
      () async {
    final previousService = service;
    service = _AdjacentService();
    addTearDown(() => service = previousService);
    await player
        .playVideo([requestAlbumSong, requestAlbumCloser], fromMusic: true);
    const position = Duration(milliseconds: 18462);
    await player.onProgress(position);
    final albumId = player.state.currentQueueId;
    expect(player.addMusicRequest(requestedSong), isTrue);
    expect(player.addMusicRequest(requestAlbumCloser), isTrue);
    expect(await player.playMusicRequests(), isTrue);
    final requestId = player.state.currentQueueId;
    await player.close();

    player = _SessionPlayer(PlayerState.init(null), settings);
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = handler = MediaHandler(player);
    player.restoreSession();
    expect(player.state.isHidden, isTrue);
    expect(player.state.hasVideo, isFalse);
    expect(player.playingMusicRequests, isTrue);
    expect(player.musicRequests.single.videoId, requestAlbumCloser.videoId);
    await player.resumeSession(fromMusic: true);
    expect(player.state.currentQueueId, requestId);

    player.pause();
    expect(await player.returnFromMusicRequests(), isTrue);
    expect(player.state.currentQueueId, albumId);
    expect(player.state.position, position);
    expect(player.requestedPlaying, isFalse);
    expect(player.musicRequests.single.videoId, requestAlbumCloser.videoId);
  });

  test(
      'turning queue autoplay off stops at completion and preserves manual next',
      () async {
    await settings.setAutoplayQueue(false);
    player.setEvent(
        const MediaEvent(state: MediaState.playing, type: MediaEventType.play));
    player.setEvent(const MediaEvent(state: MediaState.completed));
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(player.state.currentlyPlaying?.videoId, 'a');
    expect(player.state.playQueue.toList(), ['b', 'c']);
    expect(player.state.playedVideos, isEmpty);
    expect(player.state.isPlaying, isFalse);
    // A late native play event cannot resume a stopped completion.
    player.setEvent(
        const MediaEvent(state: MediaState.playing, type: MediaEventType.play));
    expect(player.state.isPlaying, isFalse);

    final next = player.stream
        .firstWhere((state) => state.currentlyPlaying?.videoId == 'b');
    player.playNext();
    await next.timeout(const Duration(seconds: 2));
    expect(player.state.playQueue.toList(), ['c']);
  });

  for (final audio in [true, false]) {
    test('progress writes skip unrelated queue entries (audio: $audio)',
        () async {
      final rows = List.generate(1000,
          (index) => Video(videoId: 'recording-$index', lengthSeconds: 100));
      final queue = CountingVideoQueue(rows);
      final fixture = TestPlayerCubit(
          PlayerState.init(null).copyWith(
              videos: queue,
              currentlyPlaying: rows.last,
              isAudio: audio,
              isHidden: false),
          settings);
      addTearDown(fixture.close);
      queue.visits = 0;
      for (var second = 1; second <= 6; second++) {
        await fixture.saveProgress(second);
      }
      expect(db.getVideoPlaybackProgress(rows.last.videoId).positionSeconds, 6);
      expect(queue.visits, 0);
    });
  }

  group('Next occurrence lookup', () {
    const labels = MusicMetadata(title: 'Song', artist: 'Artist');

    test('media updates reuse the active queue index until the source changes',
        () async {
      final rows = List.generate(
          1000, (i) => Video(videoId: 'repeat', queueEntryId: 'copy-$i'));
      final queue = CountingVideoQueue(rows);
      final fixture = _LookupPlayer(
          PlayerState.init(null).copyWith(
              videos: queue, currentlyPlaying: rows.last, isHidden: false),
          settings);
      addTearDown(fixture.close);
      queue.visits = 0;
      for (var pass = 0; pass < 6; pass++) {
        expect(fixture.currentIndex, rows.length - 1);
      }
      expect(queue.visits, lessThanOrEqualTo(rows.length));
      fixture.replace(rows.reversed.toList());
      expect(fixture.currentIndex, 0);
      fixture.replace([rows.first]);
      expect(fixture.currentIndex, -1);
      fixture.replace([rows.first, rows.last]);
      expect(fixture.currentIndex, 1);
    });

    for (final automatic in [false, true]) {
      for (final missing in [0, 500]) {
        test(
            'bounds visits with $missing unavailable copies (automatic=$automatic)',
            () async {
          const count = 1000;
          final rows = List.generate(
              count,
              (index) => Video(
                    videoId: 'song-$index',
                    musicMetadata: labels,
                    explicitMusicDownload:
                        index >= count - 1 - missing && index < count - 1
                            ? 'a' * 64
                            : null,
                  ));
          final source = CountingVideoQueue(rows);
          final fixture = _LookupPlayer(
              PlayerState.init(null).copyWith(
                videos: source,
                currentlyPlaying: rows.first,
                isHidden: false,
                isAudio: true,
                playQueue: ListQueue.of(
                    rows.skip(count - 1 - missing).map(playbackQueueId)),
              ),
              settings);
          addTearDown(fixture.close);
          source.visits = 0;
          for (var pass = 0; pass < 3; pass++) {
            expect(
                fixture.adjacentMusicEntry(
                    previous: false, automatic: automatic),
                same(rows.last));
          }
          debugPrint(
              'Next: $missing missing, automatic=$automatic, ${source.visits} source visits');
          expect(source.visits, lessThanOrEqualTo(count));
        });
      }
    }

    test(
        'invalidates a missing or changed duplicate occurrence after a queue edit',
        () async {
      const now = Video(videoId: 'now', musicMetadata: labels);
      const first = Video(videoId: 'copy', musicMetadata: labels);
      const second =
          Video(videoId: 'copy', queueEntryId: 'copy#1', musicMetadata: labels);
      final fixture = _LookupPlayer(
          PlayerState.init(null).copyWith(
            videos: [now, first],
            currentlyPlaying: now,
            isHidden: false,
            isAudio: true,
            playQueue: ListQueue.of(['copy#1', 'copy']),
          ),
          settings);
      addTearDown(fixture.close);
      Object? next() => fixture.adjacentMusicEntry(previous: false);
      expect(next(), same(first));
      fixture.replace([now, first, second]);
      expect(next(), same(second));
      final replacement = second.copyWith(title: 'Updated');
      fixture.replace([now, first, replacement]);
      expect(next(), same(replacement));
      fixture.replace([now, first]);
      expect(next(), same(first));
    });
  });

  group('Previous history lookup', () {
    const labels = MusicMetadata(title: 'Song', artist: 'Artist');
    for (final (count, missing) in [
      (100, 0),
      (1000, 0),
      (3000, 0),
      (1000, 500)
    ]) {
      test(
          'bounds source visits for $count songs and $missing missing downloads',
          () async {
        final targetIndex = count - 2 - missing;
        final rows = List.generate(
            count,
            (i) => Video(
                videoId: 'song-$i',
                musicMetadata: labels,
                explicitMusicDownload:
                    i > targetIndex && i < count - 1 ? 'a' * 64 : null));
        final queue = CountingVideoQueue(rows);
        final fixture = TestPlayerCubit(
            PlayerState.init(null).copyWith(
                videos: queue,
                currentlyPlaying: rows.last,
                isHidden: false,
                isAudio: true,
                playedVideos:
                    rows.take(count - 1).map(playbackQueueId).toList()),
            settings);
        addTearDown(fixture.close);
        queue.visits = 0;
        final target = fixture.adjacentMusicEntry(previous: true);
        final visits = queue.visits;
        debugPrint(
            'Previous history: $count rows, $missing missing, $visits source visits');
        expect(target, same(rows[targetIndex]));
        expect(visits, inInclusiveRange(1, missing == 0 ? count : count * 2));
      });
    }

    test(
        'offline history follows traversal order and skips a lost device grant',
        () async {
      const active = DownloadedVideo(
          videoId: 'now',
          title: 'Now',
          quality: 'audio',
          lengthSeconds: 60,
          musicMetadata: labels,
          audioOnly: true,
          downloadComplete: true);
      final original = active.copyWith(videoId: 'saved');
      final copy = original.copyWith(queueEntryId: 'saved#1');
      final lost = active.copyWith(videoId: 'device:${'b' * 64}');
      for (final hidden in [true, false]) {
        final fixture = TestPlayerCubit(
            PlayerState.init(null).copyWith(
                offlineVideos: [copy, original, lost, active],
                offlineCurrentlyPlaying: active,
                isHidden: hidden,
                isAudio: true,
                playedVideos: ['saved', 'saved#1', lost.videoId, 'removed']),
            settings);
        try {
          expect(fixture.adjacentMusicEntry(previous: true),
              hidden ? isNull : same(copy));
        } finally {
          await fixture.close();
        }
      }
    });

    for (final hasEarlier in [true, false]) {
      test(
          'skips inaccessible occurrences and preserves history (earlier=$hasEarlier)',
          () async {
        final repeated = videos.first.copyWith(musicMetadata: labels);
        final missing = videos[1]
            .copyWith(musicMetadata: labels, explicitMusicDownload: 'a' * 64);
        final current = videos.last.copyWith(musicMetadata: labels);
        final songs = [
          if (hasEarlier) ...[repeated, repeated],
          missing,
          current
        ];
        await player.playVideo(songs,
            audio: true, startIndex: songs.length - 1);
        await player.onProgress(const Duration(seconds: 1));
        final history = player.state.playedVideos.toList();
        final adjacent = player.adjacentMusicEntry(previous: true);
        expect(history.last, 'b');
        if (hasEarlier) {
          expect(history, ['a', 'a#1', 'b']);
          expect(adjacent, same(player.state.videos[1]));
          final switched = player.stream
              .firstWhere((state) => state.currentQueueId == 'a#1');
          player.playPrevious();
          await switched.timeout(const Duration(seconds: 2));
          expect(player.state.playedVideos, ['a', 'b']);
          expect(player.state.playQueue, ['c']);
        } else {
          expect(adjacent, isNull);
          player.playPrevious();
          expect(player.state.currentQueueId, 'c');
          expect(player.state.position, Duration.zero);
          expect(player.state.playedVideos, history);
          expect(player.state.playQueue, isEmpty);
        }
      });
    }
  });

  for (final (mode, audio) in const [('Watch', false), ('Listen', true)]) {
    test('$mode accepts Previous immediately after Next', () async {
      if (audio) player.setAudio(true);
      final next = player.stream.firstWhere((s) => s.currentQueueId == 'b');
      player.playNext();
      await next.timeout(const Duration(seconds: 2));
      final previous = player.stream.firstWhere((s) => s.currentQueueId == 'a');
      player.playPrevious();
      await previous.timeout(const Duration(seconds: 2));
      expect(player.state.playedVideos, isEmpty);
      expect(player.state.playQueue, ['b', 'c']);
    });

    test('$mode reverses a pending skip without losing the opening occurrence',
        () async {
      final previousService = service;
      final pending = _PendingMetadataService();
      service = pending;
      addTearDown(() => service = previousService);
      await player.playVideo(
          [videos.first, const Video(videoId: 'b'), videos.last],
          audio: audio);
      player.playNext();
      await pending.started.future.timeout(const Duration(seconds: 2));
      expect(player.state.playedVideos, ['a']);
      expect(player.state.playQueue, ['c']);
      final command = player.state.mediaCommand;
      final reversed = player.stream.firstWhere((s) =>
          s.currentQueueId == 'a' && !identical(s.mediaCommand, command));
      player.playPrevious();
      pending.response.complete(videos[1]);
      await reversed.timeout(const Duration(seconds: 2));
      expect(player.state.currentQueueId, 'a');
      expect(player.state.playedVideos, isEmpty);
      expect(player.state.playQueue, ['b', 'c']);
    });

    test('a short $mode successor can autoplay immediately after a manual skip',
        () async {
      await player.playVideo([
        ...videos,
        const Video(videoId: 'd', formatStreams: [], adaptiveFormats: [])
      ], audio: audio);
      final next = player.stream.firstWhere((s) => s.currentQueueId == 'b');
      player.playNext();
      await next.timeout(const Duration(seconds: 2));
      final last = player.stream.firstWhere((s) => s.currentQueueId == 'c');
      player.setEvent(const MediaEvent(state: MediaState.completed));
      player.setEvent(const MediaEvent(state: MediaState.completed));
      await last.timeout(const Duration(seconds: 2));
      expect(player.state.playedVideos, ['a', 'b']);
      expect(player.state.playQueue, ['d']);
    });

    test('$mode skips past a pending item only on a second manual Next',
        () async {
      final previousService = service;
      final pending = _PendingMetadataService();
      service = pending;
      addTearDown(() => service = previousService);
      await player.playVideo(
          [videos.first, const Video(videoId: 'b'), videos.last],
          audio: audio);
      player.playNext();
      await pending.started.future.timeout(const Duration(seconds: 2));
      player.playNext(userInitiated: false);
      expect(player.state.playQueue, ['c']);
      final last = player.stream.firstWhere((s) => s.currentQueueId == 'c');
      player.playNext();
      pending.response.complete(videos[1]);
      await last.timeout(const Duration(seconds: 2));
      expect(player.state.playedVideos, ['a', 'b']);
      expect(player.state.playQueue, isEmpty);
    });
  }

  test('TV queue selection advances from the selected occurrence', () async {
    await player.playVideo([videos[0], videos[1], videos[0], videos[2]]);
    final controls =
        TvPlayerControlsCubit(const TvPlayerControlsState(), player);
    addTearDown(controls.close);
    await controls.playFromQueue(player.state.videos[2]);
    expect(player.currentIndex, 2);
    final next =
        player.stream.firstWhere((state) => state.currentQueueId == 'c');
    player.playNext();
    await next.timeout(const Duration(seconds: 2));
    expect(player.currentIndex, 3);
  });

  for (final audio in [false, true]) {
    test('queue autoplay defaults on and advances with audio=$audio', () async {
      expect(settings.state.autoplayQueue, isTrue);
      player.setAudio(audio);
      final next = player.stream
          .firstWhere((state) => state.currentlyPlaying?.videoId == 'b');
      player.setEvent(const MediaEvent(state: MediaState.completed));
      await next.timeout(const Duration(seconds: 2));
      expect(player.state.playQueue.toList(), ['c']);
    });
  }

  for (final (hideComments, tab, nextTab) in [
    (true, 1, 0),
    (false, 1, 1),
    (true, 3, 3),
  ]) {
    test('tab $tab advances to $nextTab with hiding=$hideComments', () async {
      await settings.setHideCommentsByDefault(hideComments);
      player.setAudio(true);
      player.selectTab(tab);
      final next = player.stream
          .firstWhere((state) => state.currentlyPlaying?.videoId == 'b');

      player.setEvent(const MediaEvent(state: MediaState.completed));

      final advanced = await next.timeout(const Duration(seconds: 2));
      expect(advanced.selectedFullScreenIndex, nextTab);
    });
  }

  test('a new occurrence of the same video closes the comments tab', () async {
    await settings.setHideCommentsByDefault(true);
    await player.playVideo([videos.first, videos.first], audio: true);
    player.selectTab(1);
    final nextId = player.state.playQueue.single;
    final next =
        player.stream.firstWhere((state) => state.currentQueueId == nextId);

    player.setEvent(const MediaEvent(state: MediaState.completed));

    final advanced = await next.timeout(const Duration(seconds: 2));
    expect(advanced.currentlyPlaying?.videoId, videos.first.videoId);
    expect(advanced.selectedFullScreenIndex, 0);
  });

  test('reinstalling the same queue item preserves the comments tab', () async {
    await settings.setHideCommentsByDefault(true);
    player.setAudio(true);
    player.selectTab(1);

    await player.switchToVideo(videos.first);

    expect(player.state.currentQueueId, playbackQueueId(videos.first));
    expect(player.state.selectedFullScreenIndex, 1);
  });

  for (final mini in [false, true]) {
    test(
        'queue advance settles an interrupted ${mini ? 'mini' : 'expanded'} drag',
        () async {
      if (mini) player.showMiniPlayer();
      player.videoDragStarted(DragStartDetails());
      player.videoDragged(DragUpdateDetails(
          delta: const Offset(0, 60), globalPosition: const Offset(100, 700)));
      expect(player.state.isDragging, isTrue);
      final next = player.stream
          .firstWhere((state) => state.currentlyPlaying?.videoId == 'b');
      player.setEvent(const MediaEvent(state: MediaState.completed));
      await next.timeout(const Duration(seconds: 2));
      expect(player.state.isDragging, isFalse);
      expect(player.state.isMini, mini);
      expect(player.state.top, mini ? isNull : 0);
      expect(player.state.dragDistance, 0);
      expect(player.state.showMiniPlaceholder, isFalse);
      expect(player.state.playQueue.toList(), ['c']);
    });
  }

  test('queue advance settles a drag begun while metadata was loading',
      () async {
    final previousService = service;
    final pending = _PendingMetadataService();
    service = pending;
    addTearDown(() => service = previousService);
    await player.playVideo([videos.first, const Video(videoId: 'b')]);
    player.showMiniPlayer();
    final next = player.stream
        .firstWhere((state) => state.currentlyPlaying?.videoId == 'b');
    player.setEvent(const MediaEvent(state: MediaState.completed));
    await pending.started.future;
    player.videoDragStarted(DragStartDetails());
    player.videoDragged(DragUpdateDetails(
        delta: const Offset(0, 60), globalPosition: const Offset(100, 700)));
    pending.response.complete(videos[1]);
    await next.timeout(const Duration(seconds: 2));
    expect(player.state.isDragging, isFalse);
    expect(player.state.isMini, isTrue);
    expect(player.state.top, isNull);
  });

  test('replacing video with audio settles the discarded controls drag',
      () async {
    player.showMiniPlayer();
    player.videoDragStarted(DragStartDetails());
    player.videoDragged(DragUpdateDetails(
        delta: const Offset(0, 60), globalPosition: const Offset(100, 700)));
    player.switchAudio(true);
    expect(player.state.isAudio, isTrue);
    expect(player.state.isDragging, isFalse);
    expect(player.state.isMini, isTrue);
    expect(player.state.top, isNull);
  });

  for (final repeat in PlayerRepeat.values) {
    test('queue autoplay off also stops completion in ${repeat.name}',
        () async {
      await settings.setAutoplayQueue(false);
      await settings
          .saveSetting(SettingsValue(playerRepeat, '${repeat.index}'));
      player.setAudio(true);
      player.setEvent(const MediaEvent(state: MediaState.completed));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(player.state.currentlyPlaying?.videoId, 'a');
      expect(player.state.playQueue.toList(), ['b', 'c']);
      expect(player.state.isPlaying, isFalse);
      expect(player.requestedPlaying, isFalse);
    });
  }

  test('offline completion with autoplay off records watched and retains queue',
      () async {
    await settings.setAutoplayQueue(false);
    const downloads = [
      DownloadedVideo(
          videoId: 'offline-a',
          title: 'First',
          lengthSeconds: 10,
          quality: '720p',
          downloadComplete: true),
      DownloadedVideo(
          videoId: 'offline-b',
          title: 'Second',
          lengthSeconds: 10,
          quality: '720p',
          downloadComplete: true),
    ];
    await player.playOfflineVideos(downloads);
    player.setEvent(const MediaEvent(state: MediaState.completed));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(player.state.offlineCurrentlyPlaying?.videoId, 'offline-a');
    expect(player.state.playQueue.toList(), ['offline-b']);
    expect(db.getVideoProgress('offline-a'), 1);
  });

  const offlineSongs = [
    DownloadedVideo(
        videoId: 'saved-a',
        title: 'Current',
        lengthSeconds: 120,
        quality: 'audio',
        audioOnly: true,
        downloadComplete: true),
    DownloadedVideo(
        videoId: 'saved-b',
        title: 'Existing next',
        lengthSeconds: 120,
        quality: 'audio',
        audioOnly: true,
        downloadComplete: true),
    DownloadedVideo(
        videoId: 'saved-c',
        title: 'Selected first',
        musicMetadata: MusicMetadata(title: 'Selected first', artist: 'Singer'),
        lengthSeconds: 120,
        quality: 'audio',
        audioOnly: true,
        downloadComplete: true),
    DownloadedVideo(
        videoId: 'saved-d',
        title: 'Selected second',
        musicMetadata:
            MusicMetadata(title: 'Selected second', artist: 'Singer'),
        lengthSeconds: 120,
        quality: 'audio',
        audioOnly: true,
        downloadComplete: true),
  ];
  const selectedSavedSongs = [
    Video(videoId: 'saved-c'),
    Video(videoId: 'saved-d')
  ];

  Future<void> prepareSavedQueue() async {
    for (final song in offlineSongs) {
      await db.upsertDownload(song);
    }
    player.setAudio(true);
    await player.playOfflineVideos(offlineSongs.take(2).toList());
    player.seek(const Duration(seconds: 7));
    player.pause();
  }

  Future<List<DownloadedVideo>> storeMusicDownloads() async {
    final songs = [
      for (final file in offlineSongs)
        file.copyWith(
            musicMetadata: MusicMetadata(title: file.title, artist: 'Band')),
    ];
    for (final song in songs) {
      await db.upsertDownload(song);
    }
    return songs;
  }

  test(
      'Add downloads starts an idle Music queue in the requested order with shuffle on',
      () async {
    await player.close();
    player = TestPlayerCubit(PlayerState.init(null), settings);
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = handler = MediaHandler(player);
    await settings.setShuffle(true);
    final files = await storeMusicDownloads();
    final ordered = [files[2], files[0], files[3], files[1]];
    expect(player.canAddMusicDownloadsToQueue, isTrue);
    expect(
        await player.addMusicDownloadsToQueue(ordered, isCurrent: () => true),
        isTrue);
    expect(
        player.state.offlineCurrentlyPlaying?.videoId, ordered.first.videoId);
    expect(player.state.offlineVideos.map((file) => file.videoId),
        ordered.map((file) => file.videoId));
    expect(player.state.playQueue, ordered.skip(1).map((file) => file.videoId));
    expect(player.state.isAudio, isTrue);
    expect(settings.state.playerShuffleMode, isTrue);
    expect(player.musicQueueShuffled, isFalse);

    final currentId = player.state.currentQueueId;
    final command = player.state.mediaCommand;
    await settings
        .saveSetting(SettingsValue(musicQueueLockedSettingName, 'true'));
    expect(player.canToggleMusicQueueShuffle, isFalse);
    await player.toggleMusicQueueShuffle(expectedShuffled: false);
    expect(player.state.playQueue, ordered.skip(1).map((file) => file.videoId));
    await handler.setShuffleMode(AudioServiceShuffleMode.all);
    expect(player.musicQueueShuffled, isFalse);
    expect(handler.playbackState.value.systemActions,
        isNot(contains(MediaAction.setShuffleMode)));

    await settings
        .saveSetting(SettingsValue(musicQueueLockedSettingName, 'false'));
    await player.toggleMusicQueueShuffle(expectedShuffled: false);
    expect(player.musicQueueShuffled, isTrue);
    expect(player.state.playQueue,
        unorderedEquals(ordered.skip(1).map((file) => file.videoId)));
    final enabled = player.state;
    await player.toggleMusicQueueShuffle(expectedShuffled: false);
    expect(player.state, same(enabled));

    await player.toggleMusicQueueShuffle(expectedShuffled: true);
    expect(player.musicQueueShuffled, isFalse);
    expect(settings.state.playerShuffleMode, isFalse);
    expect(player.state.playQueue, ordered.skip(1).map((file) => file.videoId));
    await handler.setShuffleMode(AudioServiceShuffleMode.all);
    expect(player.musicQueueShuffled, isTrue);
    expect(
        handler.playbackState.value.shuffleMode, AudioServiceShuffleMode.all);
    await handler.setShuffleMode(AudioServiceShuffleMode.none);
    expect(player.musicQueueShuffled, isFalse);
    expect(player.state.playQueue, ordered.skip(1).map((file) => file.videoId));
    expect(player.state.currentQueueId, currentId);
    expect(player.state.mediaCommand, same(command));
  });

  test('Add downloads leaves an active podcast alone', () async {
    await player.close();
    final podcast = FakePodcastPlayer()..start();
    player = _PodcastQueuePlayer(PlayerState.init(null), settings, podcast);
    final file = offlineSongs[2];
    await db.upsertDownload(file);
    expect(player.canAddMusicDownloadsToQueue, isFalse);
    expect(await player.addMusicDownloadsToQueue([file], isCurrent: () => true),
        isFalse);
    expect(player.state.offlineVideos, isEmpty);
    expect(podcast.active, isTrue);
    expect(podcast.stopCalls, 0);
  });

  test(
      'Add downloads appends to an existing saved queue without restarting playback or partially accepting stale files',
      () async {
    // The fixture begins in regular video playback.
    final songs = await storeMusicDownloads();
    expect(player.canAddMusicDownloadsToQueue, isFalse);
    final videoState = player.state;
    expect(await player.addMusicDownloadsToQueue(songs, isCurrent: () => true),
        isFalse);
    expect(player.state, same(videoState));
    player.setAudio(true);
    await player.playOfflineVideos(songs.take(2).toList());
    player.seek(const Duration(seconds: 7));
    player.pause();
    final before = player.state;
    final generation = player.backendPlaybackGeneration;
    final a = songs.first;
    final c = songs[2];
    expect(player.canAddMusicDownloadsToQueue, isTrue);
    for (final invalid in [
      c.copyWith(profileId: 'other'),
      c.copyWith(downloadComplete: false),
      c.copyWith(audioOnly: false),
      c.copyWith(videoId: 'absent'),
    ]) {
      expect(
          await player
              .addMusicDownloadsToQueue([a, invalid], isCurrent: () => true),
          isFalse);
      expect(player.state, same(before));
    }
    await db.upsertDownload(c.copyWith(musicMetadata: null));
    expect(await player.addMusicDownloadsToQueue([a, c], isCurrent: () => true),
        isFalse);
    expect(player.state, same(before));
    await db.upsertDownload(c);
    expect(
        await player.addMusicDownloadsToQueue([a, c], isCurrent: () => false),
        isFalse);
    expect(player.state, same(before));
    expect(await player.addMusicDownloadsToQueue([a, c], isCurrent: () => true),
        isTrue);
    final files = player.state.offlineVideos;
    expect(files.map((file) => file.videoId),
        [a.videoId, songs[1].videoId, a.videoId, c.videoId]);
    expect(files.map(playbackQueueId).toSet(), hasLength(4));
    expect(player.state.playQueue,
        [...before.playQueue, ...files.skip(2).map(playbackQueueId)]);
    expect(player.state.offlineCurrentlyPlaying,
        same(before.offlineCurrentlyPlaying));
    expect(player.state.position, before.position);
    expect(player.state.mediaCommand, same(before.mediaCommand));
    expect(player.requestedPlaying, isFalse);
    expect(player.backendPlaybackGeneration, generation);
  });

  for (final shuffle in [false, true]) {
    test('Shuffle all downloads follows its one-shot order (global=$shuffle)',
        () async {
      Future<void> reportDecoderPlay() async {
        player.setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.play));
        await (db as SembastSqfDb).db.transaction((_) async {});
      }

      final files = await storeMusicDownloads();
      final original = files.map((file) => file.videoId).toList();
      await settings.setShuffle(shuffle);
      await player.shuffleMusicDownloads(files, isCurrent: () => true);
      final order = player.state.offlineVideos.map(playbackQueueId).toList();
      expect(order, unorderedEquals(original));
      expect(files.map((file) => file.videoId), original);
      expect(player.state.currentQueueId, order.first);
      expect(player.state.playedVideos, isEmpty);
      expect(player.state.playQueue, order.skip(1));
      expect(settings.state.playerShuffleMode, shuffle);
      expect(player.musicQueueShuffled, isFalse);
      expect(player.state.videos, isEmpty);
      expect(player.state.isAudio, isTrue);
      expect(db.getPlaybackHistory(PlaybackHistoryOrigin.music), isEmpty);
      await reportDecoderPlay();
      expect(db.getPlaybackHistory(PlaybackHistoryOrigin.music).single.videoId,
          order.first);
      await player.selectQueueOccurrence(order.last);
      await reportDecoderPlay();
      expect(
          db
              .getPlaybackHistory(PlaybackHistoryOrigin.music)
              .map((entry) => entry.videoId),
          containsAll([order.first, order.last]));
    });
  }

  test('Shuffle all downloads rejects a stale or incomplete batch', () async {
    final files = await storeMusicDownloads();
    final original = player.state;
    final first = files.first;
    for (final invalid in [
      <DownloadedVideo>[],
      [first, first],
      [first, files.last.copyWith(videoId: 'missing')],
      [first, files.last.copyWith(profileId: 'another')],
      [first, files.last.copyWith(storageUri: 'content://test/replaced')],
      [first, files.last.copyWith(downloadComplete: false)],
    ]) {
      await player.shuffleMusicDownloads(invalid, isCurrent: () => true);
      expect(player.state, same(original));
    }
    await player.shuffleMusicDownloads(files, isCurrent: () => false);
    expect(player.state, same(original));
    for (final unavailable in [
      files.last.copyWith(musicMetadata: null),
      files.last.copyWith(audioOnly: false),
      files.last.copyWith(downloadFailed: true),
      files.last.copyWith(authenticationRequired: true),
    ]) {
      await db.upsertDownload(unavailable);
      await player.shuffleMusicDownloads(files, isCurrent: () => true);
      expect(player.state, same(original));
    }
  });

  for (final next in [true, false]) {
    test(
        'music enqueue into saved queue preserves playback and order (next=$next)',
        () async {
      await prepareSavedQueue();
      final before = player.state;
      final generation = player.backendPlaybackGeneration;
      final downloads = [
        for (final song in selectedSavedSongs)
          db.getDownloadByVideoId(song.videoId)!,
      ];
      expect(
          player.canEnqueueMusicSongs(selectedSavedSongs, downloads: downloads),
          isTrue);
      await db.upsertDownload(downloads.first.copyWith(
          musicMetadata:
              const MusicMetadata(title: 'Updated title', artist: 'Singer')));

      expect(
          await player.enqueueMusicSongs(selectedSavedSongs,
              next: next, downloads: downloads),
          isTrue);
      expect(
          player.state.offlineVideos
              .singleWhere((song) => song.videoId == 'saved-c')
              .musicMetadata
              ?.title,
          'Updated title');

      expect(player.state.offlineCurrentlyPlaying,
          same(before.offlineCurrentlyPlaying));
      expect(player.state.currentlyPlaying, isNull);
      expect(player.state.videos, isEmpty);
      expect(player.state.position, const Duration(seconds: 7));
      expect(player.state.mediaCommand, same(before.mediaCommand));
      expect(player.state.isAudio, isTrue);
      expect(player.requestedPlaying, isFalse);
      expect(player.backendPlaybackGeneration, generation);
      expect(player.state.playedVideos, before.playedVideos);
      expect(
          player.state.playQueue.toList(),
          next
              ? ['saved-c', 'saved-d', 'saved-b']
              : ['saved-b', 'saved-c', 'saved-d']);
      expect(
          player.state.offlineVideos.map((song) => song.videoId),
          next
              ? ['saved-a', 'saved-c', 'saved-d', 'saved-b']
              : ['saved-a', 'saved-b', 'saved-c', 'saved-d']);
    });
  }

  test('saved song copies have independent queue and notification identities',
      () async {
    await prepareSavedQueue();
    await player.close();
    player = _SessionPlayer(PlayerState.init(null), settings);
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = handler = MediaHandler(player);
    final saved = offlineSongs.first.copyWith(
        musicMetadata: const MusicMetadata(title: 'Current', artist: 'Band'));
    await db.upsertDownload(saved);
    await player.playOfflineVideos([saved], fromMusic: true);
    player.seek(const Duration(seconds: 7));
    player.pause();
    player.setEvent(const MediaEvent(
        state: MediaState.playing, type: MediaEventType.pause));
    expect(handler.playbackState.value.controls,
        contains(MediaControl.fastForward));
    expect(handler.mediaItem.value?.id, saved.videoId);
    final before = player.state;
    final generation = player.backendPlaybackGeneration;
    final copied = List.filled(2, const Video(videoId: 'saved-a'));
    final downloads = List.filled(2, saved);
    expect(player.canEnqueueMusicSongs(copied, downloads: downloads), isTrue);
    expect(
        await player.enqueueMusicSongs(copied,
            next: true, downloads: downloads),
        isTrue);
    final keys = player.state.offlineVideos.map(playbackQueueId).toList();
    expect(keys, ['saved-a', 'saved-a#1', 'saved-a#2']);
    expect(player.state.offlineVideos.map((song) => song.videoId),
        ['saved-a', 'saved-a', 'saved-a']);
    expect(player.state.playQueue.toList(), keys.skip(1));
    expect(player.state.offlineCurrentlyPlaying,
        same(before.offlineCurrentlyPlaying));
    expect(player.state.mediaCommand, same(before.mediaCommand));
    expect(player.state.position, before.position);
    expect(player.backendPlaybackGeneration, generation);
    expect(handler.playbackState.value.controls,
        contains(MediaControl.skipToNext));
    expect(handler.playbackState.value.playing, isFalse);

    await handler.skipToQueueItem(2);
    expect(player.state.currentQueueId, keys.last);
    expect(handler.mediaItem.value?.id, keys.last);
    expect(player.state.offlineCurrentlyPlaying?.videoId, 'saved-a');

    final beforeRemoval = player.state;
    final undo = player.removeInactiveQueueOccurrences({keys.first, keys[1]})!;
    expect(undo.count, 2);
    expect(player.state.currentQueueId, keys.last);
    expect(player.state.offlineVideos.map(playbackQueueId), [keys.last]);
    expect(handler.playbackState.value.queueIndex, 0);
    expect(handler.playbackState.value.controls,
        contains(MediaControl.fastForward));
    expect(db.getDownloadByVideoId('saved-a')?.downloadComplete, isTrue);

    expect(player.undoQueueRemoval(undo), isTrue);
    expect(player.state.offlineVideos.map(playbackQueueId), keys);
    expect(player.state.playedVideos, beforeRemoval.playedVideos);
    expect(player.state.playQueue, beforeRemoval.playQueue);
    expect(player.state.offlineCurrentlyPlaying,
        same(beforeRemoval.offlineCurrentlyPlaying));
    expect(player.state.mediaCommand, same(beforeRemoval.mediaCommand));
    expect(handler.playbackState.value.queueIndex, 2);
    expect(player.undoQueueRemoval(undo), isFalse);
  });

  test(
      'saved queue edits refresh paused controls when the media item arrives late',
      () async {
    await player.close();
    final delayed = _DelayedMediaItemPlayer(PlayerState.init(null), settings);
    player = delayed;
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = handler = MediaHandler(player);
    final saved = offlineSongs.first.copyWith(
        musicMetadata: const MusicMetadata(title: 'Current', artist: 'Band'));
    await db.upsertDownload(saved);

    final opening = player.playOfflineVideos([saved], fromMusic: true);
    try {
      await delayed.itemReady.future.timeout(const Duration(seconds: 3));
      player.pause();
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.pause));
      expect(handler.mediaItem.value, isNull);
      expect(handler.playbackState.value.controls,
          contains(MediaControl.fastForward));
      expect(
          await player.enqueueMusicSongs([Video(videoId: saved.videoId)],
              next: false, downloads: [saved]),
          isTrue);
    } finally {
      delayed.publishItem.complete();
      await opening;
    }

    expect(handler.mediaItem.value?.id, saved.videoId);
    expect(handler.playbackState.value.playing, isFalse);
    expect(handler.playbackState.value.controls,
        contains(MediaControl.skipToNext));
  });

  test('queue edits preserve the running native playback clock', () async {
    final songs = [
      for (final video in videos.take(2))
        video.copyWith(
          lengthSeconds: 120,
          musicMetadata: MusicMetadata(title: video.videoId, artist: 'Artist'),
        ),
    ];
    await player.playVideo([songs.first], audio: true, fromMusic: true);
    expect(handler.mediaItem.value?.id, songs.first.videoId);
    final playing = PlaybackState(
      processingState: AudioProcessingState.ready,
      playing: true,
      controls: const [MediaControl.pause, MediaControl.fastForward],
      queueIndex: 0,
      updatePosition: const Duration(seconds: 7),
      updateTime: DateTime.now().subtract(const Duration(seconds: 20)),
      speed: 1.5,
    );
    handler.playbackState.add(playing);
    final projectedPosition = playing.position;
    final updatedControls = handler.playbackState.firstWhere(
        (state) => state.controls.contains(MediaControl.skipToNext));

    expect(await player.enqueueMusicSongs([songs.last], next: false), isTrue);
    final updated = await updatedControls.timeout(const Duration(seconds: 2));

    expect(updated.playing, isTrue);
    expect(updated.speed, playing.speed);
    expect(updated.queueIndex, playing.queueIndex);
    expect(updated.updatePosition, greaterThanOrEqualTo(projectedPosition));
  });

  test(
      'unsupported saved queue selections are rejected without any partial insertion',
      () async {
    await prepareSavedQueue();
    final before = player.state;
    for (final songs in [
      <Video>[],
      [const Video(videoId: 'saved-c'), const Video(videoId: 'online-only')],
    ]) {
      expect(player.canEnqueueMusicSongs(songs), isFalse);
      expect(await player.enqueueMusicSongs(songs, next: true), isFalse);
      expect(player.state, same(before));
    }
    expect(
        player.canEnqueueMusicSongs(selectedSavedSongs,
            downloads: offlineSongs
                .skip(2)
                .map((song) => song.copyWith(profileId: 'other'))
                .toList()),
        isFalse);
    expect(
        await player.enqueueMusicSongs(selectedSavedSongs,
            next: false, downloads: [offlineSongs[2]]),
        isFalse);
    expect(
        await player.enqueueMusicSongs(
            List.filled(2, const Video(videoId: 'saved-a')),
            next: false,
            downloads: [
              offlineSongs.first,
              offlineSongs.first.copyWith(profileId: 'other'),
            ]),
        isFalse);
    expect(player.state, same(before));
  });

  test('explicit saved enqueue rejects changes to the file, owner or rendition',
      () async {
    await prepareSavedQueue();
    final saved = offlineSongs.last.copyWith(
        accountId: 'account',
        folderUri: 'content://files/tree/music',
        storageUri: 'content://files/document/song',
        musicFormat: MusicDownloadFormat.mp3,
        container: DownloadContainer.webm);
    final digest = 'a' * 64;
    final provenance = DownloadPlaybackProvenance.tryFromJson({
      'version': 1,
      'profileId': saved.profileId,
      'accountId': saved.accountId,
      'origin': 'https://music.example',
      'contentId': saved.videoId,
      'audioOnly': true,
      'container': 'webm',
      'audio': {
        'itag': '251',
        'clen': '4096',
        'lmt': '1',
        'typeSha256': digest,
        'audioTrackSha256': null,
        'trackDimensionsSha256': digest,
      },
      'videoHeight': null,
      'defaultAudioTrack': true,
      'byteLength': 4096,
      'sha256': digest,
    })!;
    final explicit = [offlineSongs[2], saved];
    final before = player.state;
    for (final changed in [
      saved.copyWith(storageUri: 'content://files/document/other'),
      saved.copyWith(folderUri: 'content://files/tree/other'),
      saved.copyWith(storageUri: null, folderUri: null),
      saved.copyWith(musicFormat: MusicDownloadFormat.opus),
      saved.copyWith(container: DownloadContainer.mp4),
      saved.copyWith(accountId: 'other'),
      saved.copyWith(audioTrackId: 'another-language'),
      saved.copyWith(playbackProvenance: provenance),
    ]) {
      await db.upsertDownload(changed);
      expect(
          player.canEnqueueMusicSongs(selectedSavedSongs, downloads: explicit),
          isFalse);
      expect(
          await player.enqueueMusicSongs(selectedSavedSongs,
              next: true, downloads: explicit),
          isFalse);
      expect(player.state, same(before));
    }
  });

  test('music enqueue rechecks completed saved rows when a menu becomes stale',
      () async {
    await prepareSavedQueue();
    final before = player.state;
    expect(player.canEnqueueMusicSongs(selectedSavedSongs), isTrue);
    await db.upsertDownload(offlineSongs[3].copyWith(downloadComplete: false));
    expect(await player.enqueueMusicSongs(selectedSavedSongs, next: false),
        isFalse);
    expect(player.state, same(before));
  });

  test('music enqueue cannot change an old profile queue', () async {
    await prepareSavedQueue();
    final before = player.state;
    final next = await db.createProfile('Another listener');
    await db.useProfile(next.id);
    expect(player.canEnqueueMusicSongs(selectedSavedSongs), isFalse);
    expect(await player.enqueueMusicSongs(selectedSavedSongs, next: true),
        isFalse);
    expect(player.state, same(before));
  });

  test('offline Music occurrences cannot enter a video-mode queue', () async {
    await player.playVideo(videos, audio: false);
    final before = player.state;
    expect(before.isAudio, isFalse);
    final song = videos.first;
    expect(player.canEnqueueMusicSongs([song]), isTrue);

    for (final marked in [
      song.copyWith(explicitMusicDownload: 'a' * 64),
      song.copyWith(playbackSourceId: CachedMusicPlayback('b' * 64, 'c' * 64)),
    ]) {
      expect(player.canEnqueueMusicSongs([marked]), isFalse);
      expect(await player.enqueueMusicSongs([marked], next: true), isFalse);
      expect(player.state, same(before));
    }
  });

  test('music enqueue retains duplicate occurrences in the active online queue',
      () async {
    await player.playVideo(
        videos.map((video) => video.copyWith(lengthSeconds: 120)).toList(),
        audio: true);
    player.seek(const Duration(seconds: 7));
    final before = player.state;
    final generation = player.backendPlaybackGeneration;
    final selection = [videos.first, videos.first];
    expect(player.canEnqueueMusicSongs(selection), isTrue);
    expect(await player.enqueueMusicSongs(selection, next: true), isTrue);
    expect(player.state.currentlyPlaying, same(before.currentlyPlaying));
    expect(player.state.position, before.position);
    expect(player.state.mediaCommand, same(before.mediaCommand));
    expect(player.backendPlaybackGeneration, generation);
    expect(player.state.videos.map(playbackQueueId),
        ['a', 'a#1', 'a#2', 'b', 'c']);
    expect(player.state.playQueue.toList(), ['a#1', 'a#2', 'b', 'c']);
  });

  test('only the originating card controls the edited Music queue', () async {
    const MusicCardOrigin origin = (
      surface: MusicCardSurface.homeShelf,
      collectionId: 'on-repeat',
      entryId: 'a#1',
    );
    const MusicCardOrigin otherOccurrence = (
      surface: MusicCardSurface.homeShelf,
      collectionId: 'on-repeat',
      entryId: 'a',
    );
    const MusicCardOrigin otherCollection = (
      surface: MusicCardSurface.homeShelf,
      collectionId: 'rediscover',
      entryId: 'a#1',
    );
    const MusicCardOrigin nextSong = (
      surface: MusicCardSurface.homeShelf,
      collectionId: 'on-repeat',
      entryId: 'c',
    );
    const played =
        MediaEvent(state: MediaState.playing, type: MediaEventType.play);
    const paused =
        MediaEvent(state: MediaState.pause, type: MediaEventType.pause);
    final tracks = [
      for (final video in videos)
        video.copyWith(
            lengthSeconds: 120,
            musicMetadata: MusicMetadata(title: video.videoId, artist: 'Band')),
    ];
    final queue = [tracks.first, ...tracks];
    await player.playMusicFromCard(queue, origin: origin, startIndex: 1);
    player.setEvent(played);
    expect(player.musicCardPlaying(origin), isTrue);
    expect(player.musicCardPlaying(otherOccurrence), isNull);
    expect(player.musicCardPlaying(otherCollection), isNull);

    const position = Duration(milliseconds: 24321);
    await player.onProgress(position);
    player.moveQueueOccurrence('c', beforeId: 'b');
    expect(await player.enqueueMusicSongs([tracks.first], next: false), isTrue);
    final before = player.state;
    final generation = player.playlistGeneration;
    final occurrence = player.playbackOccurrenceRevision;
    expect(before.currentQueueId, 'a#1');
    expect(before.playQueue, ['c', 'b', 'a#2']);

    expect(player.toggleMusicCard(otherOccurrence), isFalse);
    expect(player.toggleMusicCard(otherCollection), isFalse);
    expect(player.state, same(before));

    expect(player.toggleMusicCard(origin), isTrue);
    expect(player.state.mediaCommand?.type, MediaCommandType.pause);
    player.setEvent(paused);
    expect(player.musicCardPlaying(origin), isFalse);
    expect(player.toggleMusicCard(origin), isTrue);
    expect(player.state.mediaCommand?.type, MediaCommandType.play);
    player.setEvent(played);
    expect(player.musicCardPlaying(origin), isTrue);
    expect(player.state.currentlyPlaying, same(before.currentlyPlaying));
    expect(player.state.position, position);
    expect(player.state.playedVideos, before.playedVideos);
    expect(player.state.playQueue, before.playQueue);
    expect(player.state.videos, before.videos);
    expect(player.playlistGeneration, generation);
    expect(player.playbackOccurrenceRevision, occurrence);

    await player.selectQueueOccurrence('c');
    player.setEvent(played);
    expect(player.state.currentQueueId, 'c');
    expect(player.musicCardPlaying(origin), isTrue);
    expect(player.musicCardPlaying(nextSong), isNull);

    await player.playMusicFromCard(queue,
        origin: otherCollection, startIndex: 1);
    player.setEvent(played);
    expect(player.state.currentQueueId, 'a#1');
    expect(player.musicCardPlaying(otherCollection), isTrue);
    expect(player.musicCardPlaying(origin), isNull);
    expect(player.toggleMusicCard(origin), isFalse);

    await player.playVideo(queue, fromMusic: true, startIndex: 1);
    player.setEvent(played);
    expect(player.state.currentQueueId, 'a#1');
    expect(player.musicCardPlaying(otherCollection), isNull);
    expect(player.toggleMusicCard(otherCollection), isFalse);
  });

  test('queue removal Undo restores duplicate IDs and the exact shuffle order',
      () async {
    await settings.setShuffle(true);
    final songs = [videos[0], videos[1], videos[0], videos[2], videos[0]];
    await player.playVideo(songs, audio: true, fromMusic: true);
    player.setEvent(const MediaEvent(state: MediaState.playing));
    player.seek(const Duration(seconds: 7));
    final before = player.state;
    final decoder = player.backendPlaybackGeneration;
    final sourceIds = before.videos.map(playbackQueueId).toList();
    final removed = {sourceIds[2], sourceIds[4]};
    final undo =
        player.removeInactiveQueueOccurrences({...removed, sourceIds.first})!;
    expect(undo.count, 2);
    expect(player.state.playQueue,
        before.playQueue.where((id) => !removed.contains(id)));

    expect(player.undoQueueRemoval(undo), isTrue);
    expect(player.state.videos.map(playbackQueueId), sourceIds);
    expect(player.state.playQueue, before.playQueue);
    expect(player.state.currentlyPlaying, same(before.currentlyPlaying));
    expect(player.state.position, before.position);
    expect(player.state.mediaCommand, same(before.mediaCommand));
    expect(player.backendPlaybackGeneration, decoder);

    final staleUndo = player.removeInactiveQueueOccurrences(removed)!;
    final generation = player.playlistGeneration;
    // Reuse the surviving IDs in a new queue to exercise ownership rather
    // than relying on an ID collision to reject the old Undo.
    await player.playVideo(videos, audio: true, fromMusic: true);
    expect(player.playlistGeneration, greaterThan(generation));
    final replacement = player.state;
    expect(player.undoQueueRemoval(staleUndo), isFalse);
    expect(player.state, same(replacement));
  });

  test('queue removal Undo restores each side of a newly playing song',
      () async {
    await player.playVideo(
      [videos[0], videos[1], videos[2], videos[1]],
      audio: true,
      fromMusic: true,
    );
    final ids = player.state.videos.map(playbackQueueId).toList();
    final undo = player.removeInactiveQueueOccurrences({ids[1], ids[3]})!;
    await player.selectQueueOccurrence(ids[2]);
    expect(player.state.currentQueueId, ids[2]);
    final playing = player.state.currentlyPlaying;
    final decoder = player.backendPlaybackGeneration;

    expect(player.undoQueueRemoval(undo), isTrue);
    expect(player.state.videos.map(playbackQueueId), ids);
    expect(player.state.playedVideos, ids.take(2));
    expect(player.state.playQueue, [ids[3]]);
    expect(player.state.currentlyPlaying, same(playing));
    expect(player.backendPlaybackGeneration, decoder);
  });

  test(
      'media queue selection switches playback and publishes matching metadata',
      () async {
    await handler.skipToQueueItem(1);

    expect(player.state.currentlyPlaying?.videoId, 'b');
    expect(player.state.playedVideos, ['a']);
    expect(player.state.playQueue, ['c']);
    expect(handler.mediaItem.value?.id, 'b');
  });

  test('stale media queue indices leave playback unchanged', () async {
    for (final index in [-1, videos.length]) {
      await handler.skipToQueueItem(index);
      expect(player.state.currentlyPlaying?.videoId, 'a');
      expect(handler.mediaItem.value?.id, 'a');
    }
  });

  test('car queue IDs select occurrences and expire on queue replacement',
      () async {
    const channel = MethodChannel('videre/car_media');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var rows = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setMusicQueue') {
        rows = [
          for (final row in call.arguments as List)
            Map<Object?, Object?>.from(row as Map),
        ];
        return true;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final songs = [
      for (final video in [videos.first, videos.first, videos.last])
        video.copyWith(
          lengthSeconds: 120,
          musicMetadata: MusicMetadata(title: video.videoId, artist: 'Artist'),
        ),
    ];
    await player.playVideo(songs, fromMusic: true);
    await Future<void>.delayed(Duration.zero);
    final firstId = rows[0]['id']! as int;
    final duplicateId = rows[1]['id']! as int;
    expect(firstId, isNot(duplicateId));
    expect(handler.playbackState.value.queueIndex, firstId);

    await handler.skipToQueueItem(duplicateId);
    await Future<void>.delayed(Duration.zero);
    expect(player.state.currentQueueId, 'a#1');
    expect(handler.playbackState.value.queueIndex, duplicateId);

    await player.playVideo(songs, fromMusic: true, startIndex: 2);
    await Future<void>.delayed(Duration.zero);
    expect(rows[1]['id'], isNot(duplicateId));
    await handler.skipToQueueItem(duplicateId);
    expect(player.state.currentQueueId, 'c');
  });

  test(
    'car browse edits exact occurrences in the active unlocked Music queue',
    () async {
      const channel = MethodChannel('videre/car_media');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final refreshed = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'notifyChildrenChanged') {
          refreshed.add(call.arguments as String);
        }
        return call.method == 'setMusicQueue' ? true : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      Future<Object?> request(String method, Object args) async {
        final reply = await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall(method, args)),
          null,
        );
        return channel.codec.decodeEnvelope(reply!);
      }

      Future<List<Map<Object?, Object?>>> children(String parent) async => [
            for (final row
                in await request('getQueueBrowseChildren', parent) as List)
              row as Map<Object?, Object?>,
          ];

      Future<Object?> edit(String action, Object? row) =>
          request('mutateMusicQueue', {'action': action, 'mediaId': row});

      const saved = MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: 'queuesong01',
        title: 'First song',
      );
      await MusicLibraryService.forProfile(db, db.profileId).save(saved);
      final song = saved.toVideo().copyWith(
        lengthSeconds: 120,
        formatStreams: [],
        adaptiveFormats: [],
      );
      final third = song.copyWith(videoId: 'queuesong02');
      final fourth = song.copyWith(videoId: 'queuesong03');
      final songs = [song, song, videos[1], third, fourth];
      await player.playVideo(songs, fromMusic: true);
      await Future<void>.delayed(Duration.zero);
      final mounted = player.state.currentlyPlaying;
      expect(mounted?.videoId, song.videoId);
      final generation = player.playlistGeneration;
      final root = await children(AudioService.browsableRootId);
      final savedSongs = root
          .singleWhere((row) => row['title'] == 'Saved songs')['id'] as String;
      final queue =
          root.singleWhere((row) => row['title'] == 'Queue')['id'] as String;
      final savedRow = (await children(savedSongs)).single;
      expect(savedRow['actions'], ['addToQueue']);
      await settings.saveSetting(
        SettingsValue(musicQueueLockedSettingName, 'true'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(refreshed, contains(savedSongs));
      expect((await children(savedSongs)).single['actions'], isEmpty);
      await settings.saveSetting(
        SettingsValue(musicQueueLockedSettingName, 'false'),
      );
      expect(await edit('addToQueue', savedRow['id']), isTrue);
      expect(player.state.playQueue, [
        'queuesong01#1',
        'b',
        'queuesong02',
        'queuesong03',
        'queuesong01#2',
      ]);

      final rows = await children(queue);
      final active = rows[0];
      final duplicate = rows[1];
      expect(active['actions'], isEmpty);
      expect(duplicate['actions'], ['removeFromQueue', 'moveQueueLater']);
      expect(await edit('removeFromQueue', active['id']), isFalse);
      expect(await edit('moveQueueLater', duplicate['id']), isTrue);
      expect(player.state.playQueue, [
        'b',
        'queuesong02',
        'queuesong01#1',
        'queuesong03',
        'queuesong01#2',
      ]);
      expect(await edit('moveQueueEarlier', duplicate['id']), isTrue);
      expect(player.state.playQueue.take(2), ['b', 'queuesong01#1']);

      await settings.saveSetting(
        SettingsValue(musicQueueLockedSettingName, 'true'),
      );
      expect((await children(savedSongs)).single['actions'], isEmpty);
      expect(
        (await children(
          queue,
        ))
            .every((row) => (row['actions'] as List).isEmpty),
        isTrue,
      );
      expect(await edit('addToQueue', savedRow['id']), isFalse);
      expect(await edit('removeFromQueue', duplicate['id']), isFalse);
      expect(await edit('moveQueueLater', duplicate['id']), isFalse);
      await settings.saveSetting(
        SettingsValue(musicQueueLockedSettingName, 'false'),
      );
      expect(await edit('removeFromQueue', duplicate['id']), isTrue);
      expect(await edit('removeFromQueue', duplicate['id']), isFalse);
      expect(player.state.videos.map(playbackQueueId), [
        'queuesong01',
        'b',
        'queuesong02',
        'queuesong03',
        'queuesong01#2',
      ]);
      expect(player.state.currentlyPlaying, same(mounted));
      expect(player.playlistGeneration, generation);

      await player.playVideo(songs, fromMusic: true);
      await Future<void>.delayed(Duration.zero);
      expect(await edit('removeFromQueue', duplicate['id']), isFalse);
      expect(player.state.videos.map(playbackQueueId), [
        'queuesong01',
        'queuesong01#1',
        'b',
        'queuesong02',
        'queuesong03',
      ]);

      final next = (await children(queue))[1];
      refreshed.clear();
      await handler.playFromMediaId(next['id'] as String);
      await Future<void>.delayed(Duration.zero);
      expect(player.state.currentQueueId, 'queuesong01#1');
      expect(refreshed, contains(queue));
      expect((await children(queue))[1]['actions'], isEmpty);
    },
  );

  test('notification artwork failures do not stop a playable video', () async {
    await player.close();
    player = _ArtworkFailurePlayer(PlayerState.init(null), settings);
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = handler = MediaHandler(player);

    await player.playVideo([videos.first]);

    expect(player.state.currentlyPlaying?.videoId, 'a');
    expect(player.state.isClosing, isFalse);
    expect(player.state.videos, [videos.first]);
  });

  test('selecting a shuffled video removes it from upcoming playback',
      () async {
    await settings.setShuffle(true);
    // Leave the predictable initial order in place; shuffle must preserve it
    // apart from the selected item, rather than reshuffling after each tap.
    final switched = player.stream
        .firstWhere((state) => state.currentlyPlaying?.videoId == 'b');
    player.skipToVideo(1);
    await switched;

    expect(player.state.playedVideos, ['a']);
    expect(player.state.playQueue, ['c']);
    final next = player.stream
        .firstWhere((state) => state.currentlyPlaying?.videoId == 'c');
    player.playNext();
    await next;
    expect(player.state.playedVideos, ['a', 'b']);
    expect(player.state.playQueue, isEmpty);
  });

  test('reordering one shuffled occurrence does not reshuffle other songs',
      () async {
    await player.playVideo([
      ...videos,
      const Video(videoId: 'd', formatStreams: [], adaptiveFormats: []),
      const Video(videoId: 'e', formatStreams: [], adaptiveFormats: []),
    ]);
    await settings.setShuffle(true);
    final before = player.state.playQueue.toList();
    player.onQueueReorder(1, 5);
    expect(player.state.currentlyPlaying?.videoId, 'a');
    expect(player.state.playedVideos, isEmpty);
    expect(player.state.playQueue.last, 'b');
    expect(player.state.playQueue.where((id) => id != 'b'),
        before.where((id) => id != 'b'));
  });

  test('sorting upcoming preserves playlist ownership and drives normal Next',
      () async {
    Video track(String id, String? title) => Video(
          videoId: id,
          title: title,
          formatStreams: const [],
          adaptiveFormats: const [],
          lengthSeconds: 120,
        );
    final sourceId = Object();
    final source = BackendPlayback(await db.getCurrentlySelectedServer());
    final current = track('current', 'Current').copyWith(
        musicMetadata: const MusicMetadata(title: 'Current', artist: 'Artist'),
        playbackConnection: source,
        playbackSourceId: sourceId);
    final reference = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: 'PLsort',
        profileId: db.profileId);
    await player.playPlaylist([
      track('previous', 'Previous'),
      current,
      track('zulu', 'Zulu'),
      track('first-echo', 'Ã‰cho'),
      track('missing', null),
      track('second-echo', ' echo '),
    ], reference: reference, fromMusic: true, audio: true, startIndex: 1);
    player.seek(const Duration(seconds: 17));
    final generation = player.backendPlaybackGeneration;
    final playlistGeneration = player.playlistGeneration;
    final before = player.state;
    final ids = before.videos.map(playbackQueueId).toList();
    final expected = [ids[3], ids[5], ids[2], ids[4]];
    expect(before.playQueue, ids.skip(2));

    player.sortMusicQueueUpcoming(MusicQueueSort.titleAscending);

    expect(player.state.playQueue, expected);
    expect(player.state.videos.map(playbackQueueId), ids);
    expect(player.state.playedVideos, [ids.first]);
    expect(player.state.currentQueueId, ids[1]);
    expect(player.state.currentlyPlaying, same(before.currentlyPlaying));
    expect(player.state.currentlyPlaying?.playbackSourceId, same(sourceId));
    expect(player.state.currentlyPlaying?.playbackConnection, same(source));
    expect(player.state.position, const Duration(seconds: 17));
    expect(player.state.mediaCommand, same(before.mediaCommand));
    expect(player.backendPlaybackGeneration, generation);
    expect(player.playlistGeneration, playlistGeneration);
    expect(player.playlistReference, reference);

    expect(
        await player
            .enqueueMusicSongs([track('aardvark', 'Aardvark')], next: false),
        isTrue);
    final appended = playbackQueueId(player.state.videos.last);
    expect(player.state.playQueue, [...expected, appended]);
    final advanced = player.stream
        .firstWhere((state) => state.currentQueueId == expected.first);
    player.playNext();
    final next = await advanced.timeout(const Duration(seconds: 2));
    expect(next.playedVideos, [...before.playedVideos, ids[1]]);
    expect(next.playQueue, [...expected.skip(1), appended]);
  });

  for (final scenario in [
    'publishes related audio before a slow artist supplement',
    'keeps published audio through inactivity and retry',
    'stops a progressing page at its hard ceiling',
    'rejects late artist results after a Music route change',
  ]) {
    test('radio $scenario', () async {
      const channel = 'UCabcdefghijklmnopqrstuv';
      const seed = Video(
          videoId: 'radioSeed01',
          isListed: true,
          authorId: channel,
          lengthSeconds: 180,
          musicMetadata: MusicMetadata(title: 'Seed', artist: 'Artist'),
          formatStreams: [],
          adaptiveFormats: []);
      const first = MusicTrack(videoId: 'radioEarly1', title: 'Related');
      const second = MusicTrack(videoId: 'radioLate01', title: 'Artist song');
      final catalog = _SlowRadioCatalog(seed.videoId);
      final idleTimers = <_RadioTestTimer>[];
      final ceilingTimers = <_RadioTestTimer>[];
      Future<void> waitUntil(bool Function() ready) async {
        final deadline = Stopwatch()..start();
        while (!ready() && deadline.elapsed < const Duration(seconds: 3)) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(ready(), isTrue);
      }

      Future<void> switchRoute() async {
        const next = Server(url: 'https://music-next.example');
        await db.upsertServer(next);
        await InstanceActivityPreferences.save(
            db,
            InstanceActivity.music,
            InstanceActivityPreference(
                primaryChoice: InstanceActivityPreferences.choiceId(next)));
      }

      // Control just the page deadlines. The app database and player's
      // ordinary futures continue to use their real timers.
      final timers = ZoneSpecification(
          createTimer: (self, delegate, zone, duration, callback) {
        if (StackTrace.current
            .toString()
            .contains('rolling_music_queue.dart')) {
          final lane = duration == const Duration(seconds: 60)
              ? ceilingTimers
              : duration > const Duration(seconds: 18)
                  ? idleTimers
                  : null;
          if (lane != null) {
            final timer = _RadioTestTimer(zone.bindCallback(callback));
            lane.add(timer);
            return timer;
          }
        }
        return delegate.createTimer(zone, duration, callback);
      });
      await runZoned(() async {
        try {
          await player.playMusicSongRadio(seed,
              queueTitle: 'Related radio', catalog: catalog);
          await catalog.relatedStarted.future
              .timeout(const Duration(seconds: 3));
          expect(ceilingTimers.single.isActive, isTrue);
          expect(idleTimers, isEmpty);
          player.confirmMusicStartup(player.state.currentlyPlaying!,
              generation: player.backendPlaybackGeneration);
          await waitUntil(() => idleTimers.isNotEmpty);
          final initialDeadline = idleTimers.last;
          catalog.related.complete([first]);
          await catalog.supplementStarted.first.future
              .timeout(const Duration(seconds: 3));
          final original = catalog.supplementCurrent!;
          expect(original(), isTrue);
          expect(player.state.playQueue, [first.videoId]);
          expect(initialDeadline.isActive, isFalse);

          if (scenario.startsWith('stops')) {
            final beforeProgress = idleTimers.last;
            catalog.supplementProgress?.call();
            expect(beforeProgress.isActive, isFalse);
            expect(idleTimers.last.isActive, isTrue);
            ceilingTimers.first.fire();
            expect(original(), isFalse);
            expect(player.state.playQueue, [first.videoId]);
            await switchRoute();
          } else if (scenario.startsWith('rejects')) {
            await switchRoute();
            expect(original(), isFalse);
            await waitUntil(() => !ceilingTimers.first.isActive);
          } else if (scenario.startsWith('keeps')) {
            idleTimers.last.fire();
            expect(original(), isFalse);
            expect(player.state.playQueue, [first.videoId]);
            await catalog.supplementStarted.last.future
                .timeout(const Duration(seconds: 3));
            expect(catalog.supplementCurrent?.call(), isTrue);
          } else {
            initialDeadline.fire();
            expect(original(), isTrue);
            expect(player.playlistLoadingError, isNull);
          }

          catalog.supplementPartial?.call([first, second]);
          catalog.supplement.complete([first, second]);
          final shouldAppend =
              scenario.startsWith('publishes') || scenario.startsWith('keeps');
          if (shouldAppend) {
            await waitUntil(
                () => player.state.playQueue.contains(second.videoId));
          } else {
            await Future<void>.delayed(Duration.zero);
          }
          expect(player.state.playQueue,
              [first.videoId, if (shouldAppend) second.videoId]);
        } finally {
          if (!catalog.related.isCompleted) catalog.related.complete([]);
          if (!catalog.supplement.isCompleted) catalog.supplement.complete([]);
        }
      }, zoneSpecification: timers);
    });
  }

  test('a song mix starts its seed while related tracks are pending', () async {
    const seed = Video(
        videoId: 'MixSeed0001',
        lengthSeconds: 120,
        musicMetadata: MusicMetadata(title: 'Seed', artist: 'Seed Artist'),
        adaptiveFormats: [],
        formatStreams: []);
    const manual = MusicTrack(videoId: 'MixManual01', title: 'Manual song');
    const related = MusicTrack(videoId: 'MixTrack001', title: 'Related song');
    final candidates = Completer<List<MusicTrack>>();
    final lookupStartedWith = Completer<String?>();
    var selectionIsCurrent = true;
    final started = player.playMusicMix(seed,
        queueTitle: 'Mix from Seed',
        loadCandidates: (_) {
          lookupStartedWith.complete(player.state.currentQueueId);
          return candidates.future;
        },
        isCurrent: () => selectionIsCurrent);
    addTearDown(() async {
      if (!candidates.isCompleted) candidates.complete([]);
      await started;
    });

    expect(await lookupStartedWith.future.timeout(const Duration(seconds: 2)),
        seed.videoId);
    expect(await started.timeout(const Duration(seconds: 2)), isTrue);
    expect(player.state.isAudio, isTrue);
    expect(player.isPlaylistLoading, isTrue);
    expect(player.playlistComplete, isFalse);
    expect(player.state.playQueue, isEmpty);

    selectionIsCurrent = false;
    player.enqueueQueueCopies([manual.toVideo()], next: false);
    player.seek(const Duration(seconds: 17));
    final before = player.state;
    final playbackGeneration = player.backendPlaybackGeneration;
    final playlistGeneration = player.playlistGeneration;
    final filled = player.stream
        .firstWhere((state) => state.playQueue.contains(related.videoId));
    candidates.complete([
      const MusicTrack(videoId: 'MixSeed0001', title: 'Seed'),
      manual,
      related,
      related,
    ]);
    final after = await filled.timeout(const Duration(seconds: 2));

    expect(after.playQueue, [manual.videoId, related.videoId]);
    expect(player.isPlaylistLoading, isFalse);
    expect(player.playlistComplete, isTrue);
    expect(after.currentQueueId, seed.videoId);
    expect(after.currentlyPlaying, same(before.currentlyPlaying));
    expect(after.position, const Duration(seconds: 17));
    expect(after.mediaCommand, same(before.mediaCommand));
    expect(player.backendPlaybackGeneration, playbackGeneration);
    expect(player.playlistGeneration, playlistGeneration);
  });

  test('a failed song mix lookup leaves the seed playing and can retry',
      () async {
    const seed = Video(
        videoId: 'MixSeed0001',
        musicMetadata: MusicMetadata(title: 'Seed', artist: 'Seed Artist'),
        adaptiveFormats: [],
        formatStreams: []);
    final candidates = Completer<List<MusicTrack>>();
    const related = MusicTrack(videoId: 'MixTrack001', title: 'Related song');
    var requests = 0;
    addTearDown(() {
      if (!candidates.isCompleted) candidates.complete([]);
    });
    expect(
        await player
            .playMusicMix(seed,
                queueTitle: 'Mix from Seed',
                loadCandidates: (_) async {
                  if (requests++ == 0) return candidates.future;
                  return [related];
                },
                isCurrent: () => true)
            .timeout(const Duration(seconds: 2)),
        isTrue);
    final before = player.state;
    final finished = Completer<void>();
    void watchLoading() {
      if (player.playlistLoadingError != null && !finished.isCompleted) {
        finished.complete();
      }
    }

    player.playlistLoadingRevision.addListener(watchLoading);
    try {
      candidates.completeError(StateError('Related tracks unavailable'));
      await finished.future.timeout(const Duration(seconds: 2));
    } finally {
      player.playlistLoadingRevision.removeListener(watchLoading);
    }

    expect(player.isPlaylistLoading, isFalse);
    expect(player.playlistLoadingError, isA<StateError>());
    expect(player.state.playQueue, isEmpty);
    expect(player.state.currentQueueId, seed.videoId);
    expect(player.state.currentlyPlaying, same(before.currentlyPlaying));
    expect(player.state.mediaEvent, same(before.mediaEvent));
    expect(player.state.mediaCommand, same(before.mediaCommand));

    final filled =
        player.stream.firstWhere((s) => s.playQueue.contains(related.videoId));
    player.retryPlaylistLoading();
    expect((await filled.timeout(const Duration(seconds: 2))).playQueue,
        [related.videoId]);
    expect(requests, 2);
    expect(player.playlistComplete, isTrue);
  });

  test('song mix refills from its pool after advancement and removal',
      () async {
    const seed = Video(
        videoId: 'MixSeed0001',
        musicMetadata: MusicMetadata(title: 'Seed', artist: 'Seed Artist'),
        adaptiveFormats: [],
        formatStreams: []);
    final priorService = service;
    service = _AdjacentService();
    addTearDown(() => service = priorService);
    final missingAccount = WatchVideoAccount.fromServer(
        const Server(url: 'https://unavailable-origin.example'));
    final pool = List.generate(
        13,
        (index) => MusicTrack(
            videoId: 'Track${index.toString().padLeft(6, '0')}',
            title: 'Song $index'));
    final initial = player.stream.firstWhere((s) => s.playQueue.length == 10);
    expect(
        await player.playMusicMix(seed,
            queueTitle: 'Mix from Seed',
            loadCandidates: (_) async => [
                  for (var i = 0; i < 11; i++)
                    MusicTrack(
                        videoId: 'Bound${i.toString().padLeft(6, '0')}',
                        title: 'Unavailable $i',
                        watchSource: missingAccount),
                  ...pool,
                ],
            isCurrent: () => true),
        isTrue);
    expect((await initial.timeout(const Duration(seconds: 2))).playQueue,
        pool.take(10).map((track) => track.videoId));

    final played = player.stream.firstWhere((s) =>
        s.currentQueueId == pool.first.videoId &&
        s.playQueue.contains(pool[10].videoId));
    player.playNext();
    final next = await played.timeout(const Duration(seconds: 2));
    expect(next.currentQueueId, pool.first.videoId);
    expect(next.playedVideos, [seed.videoId]);
    expect(next.playQueue, pool.skip(1).take(10).map((track) => track.videoId));

    final afterRemoval =
        player.stream.firstWhere((s) => s.playQueue.contains(pool[11].videoId));
    player.removeInactiveQueueOccurrences({pool[2].videoId});
    expect((await afterRemoval.timeout(const Duration(seconds: 2))).playQueue, [
      for (final (index, track) in pool.indexed)
        if (index > 0 && index <= 11 && index != 2) track.videoId,
    ]);
  });

  test('song mix continues from an admitted song once its pool runs out',
      () async {
    const seed = Video(
        videoId: 'MixSeed0001',
        musicMetadata: MusicMetadata(title: 'Seed', artist: 'Seed Artist'),
        adaptiveFormats: [],
        formatStreams: []);
    final priorService = service;
    service = _AdjacentService();
    addTearDown(() => service = priorService);
    final pool = List.generate(
        10,
        (index) => MusicTrack(
            videoId: 'Track${index.toString().padLeft(6, '0')}',
            title: 'Song $index'));
    const fresh = MusicTrack(videoId: 'MixFresh001', title: 'Related');
    final catalog = _MixRefillCatalog();
    addTearDown(() {
      if (!catalog.page.isCompleted) catalog.page.complete([]);
    });
    final initial = player.stream.firstWhere((s) => s.playQueue.length == 10);
    expect(
        await player.playMusicMix(seed,
            queueTitle: 'Mix from Seed',
            catalog: catalog,
            loadCandidates: (_) async => pool,
            isCurrent: () => true),
        isTrue);
    await initial.timeout(const Duration(seconds: 2));
    expect(catalog.requested.isCompleted, isFalse);

    player.playNext();
    final (_, from, excluded) =
        await catalog.requested.future.timeout(const Duration(seconds: 2));
    expect(pool.map((track) => track.videoId), contains(from.videoId));
    expect(
        excluded, containsAll([seed.videoId, ...pool.map((t) => t.videoId)]));
    final filled = player.stream.firstWhere((s) =>
        s.currentQueueId == pool.first.videoId &&
        s.playQueue.contains(fresh.videoId));
    catalog.page.complete([pool.last, fresh, fresh]);
    final after = await filled.timeout(const Duration(seconds: 2));
    expect(after.currentQueueId, pool.first.videoId);
    expect(after.playQueue, [
      ...pool.skip(1).map((track) => track.videoId),
      fresh.videoId,
    ]);
  });

  for (final userInitiated in [true, false]) {
    test(
        userInitiated
            ? 'Next waits for pending song mix tracks and advances'
            : 'song completion waits for pending mix tracks and advances',
        () async {
      const seed = Video(
          videoId: 'MixSeed0001',
          musicMetadata: MusicMetadata(title: 'Seed', artist: 'Seed Artist'),
          adaptiveFormats: [],
          formatStreams: []);
      const related = MusicTrack(videoId: 'MixTrack001', title: 'Related song');
      final previousService = service;
      final catalog = _AdjacentService();
      service = catalog;
      addTearDown(() => service = previousService);
      final candidates = Completer<List<MusicTrack>>();
      addTearDown(() {
        if (!candidates.isCompleted) candidates.complete([]);
      });

      expect(
          await player
              .playMusicMix(seed,
                  queueTitle: 'Mix from Seed',
                  loadCandidates: (_) => candidates.future,
                  isCurrent: () => true)
              .timeout(const Duration(seconds: 2)),
          isTrue);
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      if (userInitiated) {
        player.playNext();
      } else {
        player.setEvent(const MediaEvent(state: MediaState.completed));
      }
      expect(player.state.currentQueueId, seed.videoId);
      expect(player.state.playQueue, isEmpty);

      final advanced = player.stream
          .firstWhere((state) => state.currentQueueId == related.videoId);
      candidates.complete([related]);
      final next = await advanced.timeout(const Duration(seconds: 2));

      expect(next.playedVideos, [seed.videoId]);
      expect(next.playQueue, isEmpty);
      expect(catalog.requests, [related.videoId]);
    });
  }

  test('waiting Next opens a manual song before mix lookup completes',
      () async {
    const seed = Video(
        videoId: 'MixSeed0001',
        musicMetadata: MusicMetadata(title: 'Seed', artist: 'Seed Artist'),
        adaptiveFormats: [],
        formatStreams: []);
    const manual = Video(
        videoId: 'MixManual01',
        musicMetadata: MusicMetadata(title: 'Manual song', artist: 'Other'),
        adaptiveFormats: [],
        formatStreams: []);
    const related = MusicTrack(videoId: 'MixTrack001', title: 'Related song');
    final candidates = Completer<List<MusicTrack>>();
    addTearDown(() {
      if (!candidates.isCompleted) candidates.complete([]);
    });
    expect(
        await player
            .playMusicMix(seed,
                queueTitle: 'Mix from Seed',
                loadCandidates: (_) => candidates.future,
                isCurrent: () => true)
            .timeout(const Duration(seconds: 2)),
        isTrue);

    player.playNext();
    expect(player.state.currentQueueId, seed.videoId);
    expect(player.state.playQueue, isEmpty);
    final advanced = player.stream
        .firstWhere((state) => state.currentQueueId == manual.videoId);
    expect(await player.enqueueMusicSongs([manual], next: false), isTrue);
    final next = await advanced.timeout(const Duration(seconds: 2));

    expect(next.playedVideos, [seed.videoId]);
    expect(next.playQueue, isEmpty);
    expect(player.isPlaylistLoading, isTrue);
    expect(player.playlistComplete, isFalse);

    final filled = player.stream
        .firstWhere((state) => state.playQueue.contains(related.videoId));
    candidates.complete([related]);
    final after = await filled.timeout(const Duration(seconds: 2));
    expect(after.currentQueueId, manual.videoId);
    expect(after.playQueue, [related.videoId]);
  });

  test('steering a seeded mix preserves the active track and manual edits',
      () async {
    const seed = Video(
        videoId: 'MixSeed0001',
        musicMetadata: MusicMetadata(title: 'Seed', artist: 'Seed Artist'),
        adaptiveFormats: [],
        formatStreams: []);
    const pool = [
      MusicTrack(videoId: 'MixTrack001', title: 'One', artists: ['Other']),
      MusicTrack(videoId: 'MixTrack002', title: 'Two', artists: ['Second']),
      MusicTrack(videoId: 'MixTrack003', title: 'Three', artists: ['Third']),
      MusicTrack(videoId: 'MixTrack004', title: 'Four', artists: ['Fourth']),
      MusicTrack(
          videoId: 'MixTrack005', title: 'Five', artists: ['Seed Artist']),
      MusicTrack(videoId: 'MixTrack006', title: 'Six', artists: ['Sixth']),
      MusicTrack(
          videoId: 'MixTrack007', title: 'Seven', artists: ['Seed Artist']),
    ];
    final filled = player.stream
        .firstWhere((state) => state.playQueue.contains(pool.first.videoId));
    expect(
        await player.playMusicMix(seed,
            queueTitle: 'Mix from Seed',
            loadCandidates: (_) async => pool,
            isCurrent: () => true),
        isTrue);
    await filled.timeout(const Duration(seconds: 2));
    expect(player.state.currentQueueId, seed.videoId);
    expect(player.state.playQueue, pool.map((track) => track.videoId));

    player.enqueueQueueCopies([
      pool.first.toVideo(),
      const Video(
          videoId: 'MixManual01', adaptiveFormats: [], formatStreams: [])
    ], next: true);
    final duplicate = player.state.playQueue.first;
    expect(duplicate, isNot(pool.first.videoId));
    player.moveMusicQueueOccurrence('MixTrack004', beforeId: 'MixTrack002');
    player.removeInactiveQueueOccurrences({'MixTrack003'});
    await db.saveFilter(VideoFilter(value: 'Five')..hideFromFeed = true);
    player.seek(const Duration(seconds: 17));
    final before = player.state;

    expect(player.steerMusicMix(MusicMixSteering.moreFromSeedArtist), isTrue);
    expect(player.state.playQueue, [
      duplicate,
      'MixManual01',
      'MixTrack007',
      'MixTrack004',
      'MixTrack002',
      'MixTrack006',
    ]);
    expect(player.state.currentlyPlaying, same(before.currentlyPlaying));
    expect(player.state.playedVideos, before.playedVideos);
    expect(player.state.position, before.position);
    expect(player.state.mediaCommand, same(before.mediaCommand));
    expect(player.state.videos.map(playbackQueueId), [
      seed.videoId,
      duplicate,
      'MixManual01',
      'MixTrack007',
      'MixTrack004',
      'MixTrack002',
      'MixTrack006',
    ]);

    await player.selectQueueOccurrence('MixManual01');
    expect(player.state.playedVideos, [seed.videoId, duplicate]);
    expect(player.steerMusicMix(MusicMixSteering.moreVariety), isTrue);
    expect(player.state.playQueue,
        ['MixTrack006', 'MixTrack004', 'MixTrack002', 'MixTrack007']);
    expect(player.state.currentQueueId, 'MixManual01');
    expect(player.state.playedVideos, [seed.videoId, duplicate]);
    await player.playVideo(videos);
    expect(player.hasActiveMusicMix, isFalse);
  });

  test('mix familiarity uses permitted profile signals in editable slots',
      () async {
    const seed = Video(
        videoId: 'MixSeed0001',
        musicMetadata: MusicMetadata(title: 'Seed', artist: 'Seed Artist'),
        adaptiveFormats: [],
        formatStreams: []);
    const pool = [
      MusicTrack(
          videoId: 'MixTrack001', title: 'One', artists: ['Seed Artist']),
      MusicTrack(videoId: 'MixTrack002', title: 'Two', artists: ['Other']),
      MusicTrack(
          videoId: 'MixTrack003', title: 'Three', artists: ['Seed Artist']),
      MusicTrack(videoId: 'MixTrack004', title: 'Four', artists: ['Fourth']),
      MusicTrack(
          videoId: 'MixTrack005', title: 'Five', artists: ['Seed Artist']),
      MusicTrack(
          videoId: 'MixTrack006', title: 'Six', artists: ['Seed Artist']),
      MusicTrack(
          videoId: 'MixTrack007', title: 'Seven', artists: ['Seed Artist']),
    ];
    final library = MusicLibraryService.forProfile(db, db.profileId);
    await library.save(MusicLibraryEntry.song(pool[5].toVideo()));
    await library.save(MusicLibraryEntry.song(pool[6].toVideo()));
    await db.recordPlaybackHistory(PlaybackHistoryOrigin.music,
        HistoryVideoCache(pool[4].videoId, pool[4].title, 'Seed Artist', ''));
    final filled = player.stream
        .firstWhere((state) => state.playQueue.contains(pool.first.videoId));
    expect(
        await player.playMusicMix(seed,
            queueTitle: 'Mix from Seed',
            loadCandidates: (_) async => pool,
            isCurrent: () => true),
        isTrue);
    await filled.timeout(const Duration(seconds: 2));
    player.enqueueQueueCopies([pool[1].toVideo()], next: true);
    final manual = player.state.playQueue.first;
    expect(manual, isNot(pool[1].videoId));
    player.removeInactiveQueueOccurrences({pool[1].videoId, pool[2].videoId});
    await db.saveFilter(VideoFilter(value: 'Seven')..hideFromFeed = true);
    player.seek(const Duration(seconds: 17));
    final before = player.state;

    expect(player.steerMusicMixFamiliarity(MusicMixFamiliarity.moreFamiliar),
        isTrue);
    expect(player.state.playQueue,
        [manual, 'MixTrack005', 'MixTrack006', 'MixTrack001', 'MixTrack004']);
    player.steerMusicMix(MusicMixSteering.moreFromSeedArtist);
    expect(player.musicMixFamiliarity, MusicMixFamiliarity.moreFamiliar);

    expect(player.steerMusicMixFamiliarity(MusicMixFamiliarity.moreDiscovery),
        isTrue);
    expect(player.state.playQueue,
        [manual, 'MixTrack001', 'MixTrack005', 'MixTrack006', 'MixTrack004']);
    expect(player.musicMixSteering, MusicMixSteering.moreFromSeedArtist);
    expect(player.state.currentlyPlaying, same(before.currentlyPlaying));
    expect(player.state.playedVideos, before.playedVideos);
    expect(player.state.position, before.position);
    expect(player.state.mediaCommand, same(before.mediaCommand));

    await db.setMusicHistoryRecordingPaused(true);
    expect(player.steerMusicMixFamiliarity(MusicMixFamiliarity.moreFamiliar),
        isTrue);
    expect(player.state.playQueue,
        [manual, 'MixTrack006', 'MixTrack001', 'MixTrack005', 'MixTrack004']);

    await db.setMusicHistoryRecordingPaused(false);
    await RecommendationService.forProfile(db, db.profileId)
        .setLearningEnabled(RecommendationDomain.music, false);
    expect(player.musicMixLearningEnabled, isFalse);
    expect(player.steerMusicMix(MusicMixSteering.moreFromSeedArtist), isTrue);
    expect(player.state.playQueue,
        [manual, 'MixTrack001', 'MixTrack005', 'MixTrack006', 'MixTrack004']);
  });

  test('pending song mix tracks cannot enter a newer queue', () async {
    const seed = Video(
        videoId: 'MixSeed0001',
        musicMetadata: MusicMetadata(title: 'Seed', artist: 'Seed Artist'),
        adaptiveFormats: [],
        formatStreams: []);
    final result = Completer<List<MusicTrack>>();
    final lookupStarted = Completer<bool Function()>();
    final pending = player.playMusicMix(seed,
        queueTitle: 'Mix from Seed',
        loadCandidates: (isCurrent) {
          lookupStarted.complete(isCurrent);
          return result.future;
        },
        isCurrent: () => true);
    addTearDown(() {
      if (!result.isCompleted) result.complete([]);
    });
    expect(await pending.timeout(const Duration(seconds: 2)), isTrue);
    final current =
        await lookupStarted.future.timeout(const Duration(seconds: 2));
    expect(current(), isTrue);
    await player
        .playVideo([seed, ...videos.reversed], audio: true, fromMusic: true);
    expect(current(), isFalse);
    result.complete([const MusicTrack(videoId: 'MixTrack001', title: 'One')]);
    await Future<void>.delayed(Duration.zero);
    expect(player.state.currentQueueId, seed.videoId);
    expect(player.state.playQueue, ['c', 'b', 'a']);
    expect(player.hasActiveMusicMix, isFalse);
  });

  test('an artist mix deduplicates songs and keeps manual edits when steered',
      () async {
    const firstId = 'UCabcdefghijklmnopqrstuv';
    const secondId = 'UCABCDEFGHIJKLMNOPQRSTUV';
    const first = MusicArtist(id: firstId, name: 'Artist');
    const second = MusicArtist(id: secondId, name: 'Guest');
    const anchor = MusicTrack(
        videoId: 'MixTrack002',
        title: 'First verified song',
        artistCredits: [
          MusicArtistCredit(name: 'Artist alias', id: firstId),
        ]);
    const removed = MusicTrack(
        videoId: 'MixTrack005',
        title: 'Removed song',
        artistCredits: [
          MusicArtistCredit(name: 'Guest alias', id: secondId),
        ]);
    const replacement = MusicTrack(
        videoId: 'MixTrack006',
        title: 'Another verified song',
        artistCredits: [
          MusicArtistCredit(name: 'Guest alias', id: secondId),
        ]);
    const unverified = MusicTrack(
        videoId: 'MixTrack001', title: 'Same name', artists: ['Artist']);
    const moveTarget = MusicTrack(videoId: 'MixTrack003', title: 'Move target');
    const moved = MusicTrack(videoId: 'MixTrack004', title: 'Moved song');

    expect(
        await player.playArtistMusicMix([first, second],
            queueTitle: 'Artist mix',
            loadCandidates: (_) async => [
                  unverified,
                  anchor,
                  anchor,
                  moveTarget,
                  moved,
                  removed,
                  replacement
                ],
            isCurrent: () => true),
        isTrue);
    expect(player.state.currentQueueId, anchor.videoId);
    expect(player.musicQueueTitle, 'Artist mix');
    expect(player.state.playQueue, [
      unverified.videoId,
      moveTarget.videoId,
      moved.videoId,
      removed.videoId,
      replacement.videoId
    ]);

    player.enqueueQueueCopies([unverified.toVideo()], next: true);
    final manualCopy = player.state.playQueue.first;
    expect(manualCopy, isNot(unverified.videoId));
    player.moveMusicQueueOccurrence(moved.videoId,
        beforeId: moveTarget.videoId);
    player.removeInactiveQueueOccurrences({removed.videoId});
    player.seek(const Duration(seconds: 17));
    final before = player.state;

    expect(player.steerMusicMix(MusicMixSteering.moreFromSeedArtist), isTrue);
    expect(player.state.playQueue,
        [manualCopy, replacement.videoId, moved.videoId, moveTarget.videoId]);
    expect(player.state.currentlyPlaying, same(before.currentlyPlaying));
    expect(player.state.position, before.position);
    expect(player.state.playedVideos, before.playedVideos);
  });

  test('an artist mix needs an eligible verified seed song', () async {
    const firstId = 'UCabcdefghijklmnopqrstuv';
    const first = MusicArtist(id: firstId, name: 'Artist');
    const missing = MusicArtist(id: 'UCABCDEFGHIJKLMNOPQRSTUV', name: 'Guest');
    const sameName = MusicTrack(
        videoId: 'MixTrack001', title: 'Same name', artists: ['Artist']);
    const verified = MusicTrack(
        videoId: 'MixTrack002',
        title: 'Verified song',
        artistCredits: [
          MusicArtistCredit(name: 'Artist', id: firstId),
        ]);
    await player.playVideo(videos, audio: true);
    final before = player.state;

    for (final candidates in <List<MusicTrack>>[
      [],
      [sameName],
    ]) {
      expect(
          await player.playArtistMusicMix([first, missing],
              queueTitle: 'Artist mix',
              loadCandidates: (_) async => candidates,
              isCurrent: () => true),
          isFalse);
      expect(player.state.currentlyPlaying, same(before.currentlyPlaying));
      expect(player.state.playQueue, before.playQueue);
      expect(player.hasActiveMusicMix, isFalse);
    }

    expect(
        await player.playArtistMusicMix([first, missing],
            queueTitle: 'Artist mix',
            loadCandidates: (_) async => [verified],
            isCurrent: () => true),
        isTrue);
    expect(player.state.currentQueueId, verified.videoId);
    expect(player.state.playQueue, isEmpty);
  });

  for (final artistStart in [true, false]) {
    test(
        'a proven recording copy opens the ${artistStart ? 'artist mix' : 'rolling mix slot'}',
        () async {
      const channel = 'UCabcdefghijklmnopqrstuv';
      const artist = MusicArtist(id: channel, name: 'Artist');
      const credits = [MusicArtistCredit(name: 'Artist', id: channel)];
      const first = MusicTrack(
          videoId: 'mixorig0001',
          title: 'Recording',
          artistCredits: credits,
          uploaderChannelId: channel,
          durationSeconds: 180,
          isListed: true);
      const preferred = MusicTrack(
          videoId: 'mixbest0001',
          title: 'Recording',
          artistCredits: credits,
          uploaderChannelId: channel,
          durationSeconds: 181,
          isListed: true);
      const other = MusicTrack(videoId: 'mixelse0001', title: 'Other song');
      const seed = Video(
          videoId: 'MixSeed0001',
          musicMetadata: MusicMetadata(title: 'Seed', artist: 'Artist'),
          formatStreams: [],
          adaptiveFormats: []);
      final server = await db.getCurrentlySelectedServer();
      final requests = <String>[];
      final playability = MusicRecommendationPlayability.installForTesting(db,
          primary: server,
          respectStartupPriority: false, preflight: (candidate, _, __) async {
        requests.add(candidate.videoId);
        return true;
      });
      playability.recordPlayback(preferred.toVideo(), BackendPlayback(server),
          MusicPlayabilityOutcome.played);
      final catalog = _MixRefillCatalog();
      addTearDown(() {
        if (!catalog.page.isCompleted) catalog.page.complete([]);
      });
      Future<List<MusicTrack>> candidates(bool Function() _) async =>
          [first, other, preferred];
      if (artistStart) {
        expect(
            await player.playArtistMusicMix([artist],
                queueTitle: 'Artist mix',
                catalog: catalog,
                loadCandidates: candidates,
                isCurrent: () => true),
            isTrue);
        expect(player.state.currentQueueId, preferred.videoId);
        expect(player.state.playQueue, [other.videoId]);
      } else {
        final published = player.stream
            .firstWhere((state) => state.playQueue.contains(preferred.videoId));
        expect(
            await player.playMusicMix(seed,
                queueTitle: 'Song mix',
                catalog: catalog,
                loadCandidates: candidates,
                isCurrent: () => true),
            isTrue);
        expect((await published.timeout(const Duration(seconds: 2))).playQueue,
            [preferred.videoId, other.videoId]);
        expect(player.state.currentQueueId, seed.videoId);
      }
      expect(requests, isNot(contains(first.videoId)));
    });
  }

  test('mix steering refills from an unheard displaced song', () async {
    const artistId = 'UCabcdefghijklmnopqrstuv';
    const artist = MusicArtist(id: artistId, name: 'Artist');
    final pool = [
      for (var index = 0; index < 12; index++)
        MusicTrack(
          videoId: 'Track${index.toString().padLeft(6, '0')}',
          title: 'Song $index',
          artists: ['Artist $index'],
          artistCredits: index < 6
              ? const [MusicArtistCredit(name: 'Artist', id: artistId)]
              : const [],
        ),
    ];
    final catalog = _MixRefillCatalog();
    addTearDown(() {
      if (!catalog.page.isCompleted) catalog.page.complete([]);
    });
    expect(
        await player.playArtistMusicMix([artist],
            queueTitle: 'Artist mix',
            catalog: catalog,
            loadCandidates: (_) async => pool,
            isCurrent: () => true),
        isTrue);
    expect(player.state.playQueue, pool.skip(1).take(10).map((t) => t.videoId));

    expect(player.steerMusicMix(MusicMixSteering.moreVariety), isTrue);
    expect(player.state.playQueue, [
      ...pool.skip(6).map((t) => t.videoId),
      ...pool.skip(1).take(4).map((t) => t.videoId),
    ]);
    final advanced = player.stream
        .firstWhere((state) => state.currentQueueId == pool[6].videoId);
    final filled = player.stream
        .firstWhere((state) => state.playQueue.contains(pool[5].videoId));
    player.playNext();
    final next = await advanced.timeout(const Duration(seconds: 2));
    player.confirmMusicStartup(next.currentlyPlaying!,
        generation: player.backendPlaybackGeneration);

    final after = await filled.timeout(const Duration(seconds: 2));
    expect(after.playQueue, [
      ...pool.skip(7).map((t) => t.videoId),
      ...pool.skip(1).take(5).map((t) => t.videoId),
    ]);
    expect(catalog.requested.isCompleted, isFalse);
  });

  for (final undoAll in [false, true]) {
    test('mix steering includes restored generated songs (all=$undoAll)',
        () async {
      const anchor = Video(
          videoId: 'MixSeed0001',
          musicMetadata: MusicMetadata(title: 'Seed', artist: 'Artist'),
          adaptiveFormats: [],
          formatStreams: []);
      const first = MusicTrack(
          videoId: 'MixTrack001', title: 'First', artists: ['Artist']);
      const other = MusicTrack(
          videoId: 'MixTrack002', title: 'Other', artists: ['Other artist']);
      const deleted = MusicTrack(
          videoId: 'MixTrack003', title: 'Deleted', artists: ['Third artist']);
      const manual = MusicTrack(videoId: 'MixManual01', title: 'Manual');
      final filled = player.stream
          .firstWhere((state) => state.playQueue.contains(deleted.videoId));
      expect(
          await player.playMusicMix(anchor,
              queueTitle: 'Mix from Seed',
              loadCandidates: (_) async => [first, other, deleted],
              isCurrent: () => true),
          isTrue);
      await filled.timeout(const Duration(seconds: 2));
      player.enqueueQueueCopies([manual.toVideo()], next: true);
      player.removeInactiveQueueOccurrences({deleted.videoId});
      final before = player.state.playQueue.toList();

      final undo = player.removeInactiveQueueOccurrences(
          undoAll ? before.toSet() : {other.videoId});
      expect(player.undoQueueRemoval(undo!), isTrue);
      expect(player.state.playQueue, before);
      expect(player.canSteerMusicMix, isTrue);
      expect(player.steerMusicMix(MusicMixSteering.moreVariety), isTrue);
      expect(player.state.playQueue, [
        manual.videoId,
        other.videoId,
        first.videoId,
      ]);
    });
  }

  test('artist mix refills with fresh songs from the selected artist',
      () async {
    const artistId = 'UCabcdefghijklmnopqrstuv';
    const artist = MusicArtist(id: artistId, name: 'Artist');
    const anchor = MusicTrack(
        videoId: 'MixTrack000',
        title: 'Anchor',
        artistCredits: [MusicArtistCredit(name: 'Artist alias', id: artistId)]);
    const manual = MusicTrack(videoId: 'MixManual01', title: 'Manual song');
    const filtered = MusicTrack(videoId: 'MixFilter01', title: 'Hidden song');
    const related = MusicTrack(videoId: 'MixFresh001', title: 'Related');
    const verified = MusicTrack(
        videoId: 'MixFresh002',
        title: 'Verified',
        artistCredits: [MusicArtistCredit(name: 'Artist alias', id: artistId)]);
    final pool = List.generate(
        10,
        (index) => MusicTrack(
            videoId: 'Track${index.toString().padLeft(6, '0')}',
            title: 'Song $index'));
    final catalog = _MixRefillCatalog();
    addTearDown(() {
      if (!catalog.page.isCompleted) catalog.page.complete([]);
    });
    expect(
        await player.playArtistMusicMix([artist],
            queueTitle: 'Artist mix',
            catalog: catalog,
            loadCandidates: (_) async => [anchor, ...pool],
            isCurrent: () => true),
        isTrue);
    expect(player.state.playQueue, pool.map((track) => track.videoId));
    expect(catalog.requested.isCompleted, isFalse);
    player.steerMusicMix(MusicMixSteering.moreFromSeedArtist);
    final removed = pool.take(2).toList();
    player
        .removeInactiveQueueOccurrences(removed.map((t) => t.videoId).toSet());
    final (requestedArtist, seed, excluded) =
        await catalog.requested.future.timeout(const Duration(seconds: 2));
    expect(requestedArtist, artistId);
    expect(seed.videoId, anchor.videoId);
    expect(excluded,
        containsAll([anchor.videoId, ...removed.map((t) => t.videoId)]));
    player.enqueueQueueCopies([manual.toVideo()], next: true);
    await db
        .saveFilter(VideoFilter(value: filtered.title)..hideFromFeed = true);

    final filled =
        player.stream.firstWhere((s) => s.playQueue.contains(verified.videoId));
    catalog.page.complete([...removed, filtered, related, verified, verified]);
    final after = await filled.timeout(const Duration(seconds: 2));
    expect(after.currentQueueId, anchor.videoId);
    expect(after.playQueue, [
      manual.videoId,
      ...pool.skip(2).map((track) => track.videoId),
      verified.videoId,
    ]);
  });

  test('sorting while the next song opens leaves its transition intact',
      () async {
    final previousService = service;
    final pending = _PendingMetadataService();
    service = pending;
    addTearDown(() => service = previousService);
    const opening = Video(
        videoId: 'opening',
        musicMetadata: MusicMetadata(title: 'Opening', artist: 'Artist'));
    await player.playVideo([
      videos.first,
      opening,
      videos[1].copyWith(title: 'Zulu'),
      videos[2].copyWith(title: 'Alpha'),
    ], audio: true, fromMusic: true);
    player.playNext();
    await pending.started.future.timeout(const Duration(seconds: 2));
    final before = player.state;
    final generation = player.backendPlaybackGeneration;
    final opened = player.openingMusicEntry;
    expect(opened?.videoId, opening.videoId);
    expect(before.playQueue, ['b', 'c']);

    expect(player.canSortMusicQueueUpcoming, isFalse);
    player.sortMusicQueueUpcoming(MusicQueueSort.titleAscending);

    expect(player.state, same(before));
    expect(player.openingMusicEntry, same(opened));
    expect(player.backendPlaybackGeneration, generation);
    final advanced = player.stream
        .firstWhere((state) => state.currentQueueId == opening.videoId);
    pending.response.complete(
        opening.copyWith(formatStreams: const [], adaptiveFormats: const []));
    final next = await advanced.timeout(const Duration(seconds: 2));
    expect(next.playedVideos, ['a']);
    expect(next.playQueue, ['b', 'c']);
  });

  test('album shuffle groups the upcoming songs in source order for Next',
      () async {
    Video track(String id, {String? album}) => Video(
          videoId: id,
          formatStreams: const [],
          adaptiveFormats: const [],
          lengthSeconds: 120,
          musicMetadata: MusicMetadata(
            title: id,
            artist: 'Artist',
            albumPlaylistId: album,
          ),
        );
    await player.playVideo([
      track('previous'),
      track('current'),
      track('a1', album: 'OLAK5uy_a'),
      track('b1', album: 'OLAK5uy_b'),
      track('a2', album: 'OLAK5uy_a'),
      track('b2', album: 'OLAK5uy_b'),
    ], audio: true, fromMusic: true, startIndex: 1);
    player.seek(const Duration(seconds: 17));
    final before = player.state;
    final generation = player.backendPlaybackGeneration;
    expect(before.playQueue, ['a1', 'b1', 'a2', 'b2']);

    player.shuffleMusicQueueUpcoming(MusicQueueShuffle.albums);

    final shuffled = player.state;
    final upcoming = shuffled.playQueue.toList();
    expect(
        upcoming,
        anyOf(equals(['a1', 'a2', 'b1', 'b2']),
            equals(['b1', 'b2', 'a1', 'a2'])));
    expect(shuffled.videos.map(playbackQueueId),
        before.videos.map(playbackQueueId));
    expect(shuffled.playedVideos, ['previous']);
    expect(shuffled.currentQueueId, 'current');
    expect(shuffled.currentlyPlaying, same(before.currentlyPlaying));
    expect(shuffled.position, const Duration(seconds: 17));
    expect(shuffled.mediaCommand, same(before.mediaCommand));
    expect(player.backendPlaybackGeneration, generation);
    expect(settings.state.playerShuffleMode, isFalse);

    final advanced = player.stream
        .firstWhere((state) => state.currentQueueId == upcoming.first);
    player.playNext();
    final next = await advanced.timeout(const Duration(seconds: 2));
    expect(next.playedVideos, ['previous', 'current']);
    expect(next.playQueue, upcoming.skip(1));
  });

  test('fewer repeats preserves the explicitly queued next occurrence',
      () async {
    const music = MusicMetadata(title: 'Song', artist: 'Artist');
    final repeat = videos[0].copyWith(musicMetadata: music);
    await player.playVideo([
      repeat,
      repeat,
      videos[1].copyWith(musicMetadata: music),
      videos[2].copyWith(musicMetadata: music),
    ], audio: true, fromMusic: true);
    final duplicate = player.state.playQueue.first;
    expect(await player.enqueueMusicSongs([repeat], next: true), isTrue);
    final explicit = player.state.playQueue.first;
    final before = player.state.playQueue.toList();
    expect(duplicate, isNot(explicit));
    expect(explicit, isNot(player.state.currentQueueId));

    await settings
        .saveSetting(SettingsValue(musicQueueLockedSettingName, 'true'));
    player.shuffleMusicQueueUpcoming(MusicQueueShuffle.fewerRepeats);
    expect(player.state.playQueue, before);

    await settings
        .saveSetting(SettingsValue(musicQueueLockedSettingName, 'false'));
    player.shuffleMusicQueueUpcoming(MusicQueueShuffle.fewerRepeats);
    final shuffled = player.state.playQueue.toList();
    expect(shuffled, unorderedEquals(before));
    expect(shuffled.first, explicit);
    expect(shuffled[1], isNot(duplicate));

    player.moveMusicQueueOccurrence(duplicate, beforeId: shuffled[1]);
    expect(player.state.playQueue.take(2), [explicit, duplicate]);
    player.removeVideoFromQueue(duplicate);
    expect(player.state.playQueue, shuffled.where((id) => id != duplicate));
    expect(
        player.state.videos.map(playbackQueueId), isNot(contains(duplicate)));

    final advanced =
        player.stream.firstWhere((state) => state.currentQueueId == explicit);
    player.playNext();
    final next = await advanced.timeout(const Duration(seconds: 2));
    expect(next.currentlyPlaying?.videoId, repeat.videoId);
    expect(next.playedVideos, [playbackQueueId(repeat)]);

    final returned = player.stream
        .firstWhere((state) => state.currentQueueId == playbackQueueId(repeat));
    player.playPrevious();
    await returned.timeout(const Duration(seconds: 2));
    expect(player.state.playQueue.first, explicit);
    player.shuffleMusicQueueUpcoming(MusicQueueShuffle.fewerRepeats);
    expect(player.state.playQueue.first, explicit);
  });

  test('repeated playlist songs advance and go back by queue occurrence',
      () async {
    await player.playVideo([videos[0], videos[1], videos[0]], audio: true);
    final keys = player.state.videos.map(playbackQueueId).toList();
    expect(keys.toSet(), hasLength(3));
    expect(player.state.videos.map((video) => video.videoId), ['a', 'b', 'a']);
    expect(player.state.playQueue, [keys[1], keys[2]]);

    Future<void> move(void Function() action, String key) async {
      final changed =
          player.stream.firstWhere((state) => state.currentQueueId == key);
      action();
      await changed.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }

    await move(player.playNext, keys[1]);
    await move(player.playNext, keys[2]);
    expect(player.currentIndex, 2);
    expect(player.state.playedVideos, [keys[0], keys[1]]);
    expect(player.state.playQueue, isEmpty);
    // Android metadata and history continue identifying the real upload.
    expect(handler.mediaItem.value?.id, 'a');
    expect((await player.getMediaItem(2))?.id, 'a');
    await move(player.playPrevious, keys[1]);
    expect(player.currentIndex, 1);
    expect(player.state.playQueue, [keys[2]]);
  });

  test('shuffle selection can choose another occurrence of the same song',
      () async {
    await player.playVideo([videos[0], videos[1], videos[0]], audio: true);
    final keys = player.state.videos.map(playbackQueueId).toList();
    await settings.setShuffle(true);
    await player.skipToVideo(2);
    expect(player.state.currentQueueId, keys[2]);
    expect(player.currentIndex, 2);
    expect(player.state.playedVideos, [keys[0]]);
    expect(player.state.playQueue, [keys[1]]);
    player.generatePlayQueue();
    expect(player.state.playQueue, [keys[1]]);
  });

  test('appending videos keeps the existing Play next order', () {
    player.playVideoNext(videos.last);
    final precedingState = player.state;
    player.queueVideos([const Video(videoId: 'd')]);

    expect(precedingState.playQueue, ['c', 'b']);
    expect(player.state.playQueue, ['c', 'b', 'd']);
  });

  test('shuffled media-session selection moves an old occurrence to current',
      () async {
    await player.playVideo(videos, startIndex: 2);
    await settings.setShuffle(true);
    await handler.skipToQueueItem(0);

    expect(player.state.currentQueueId, 'a');
    expect(player.state.playedVideos, ['b', 'c']);
    final previous =
        player.stream.firstWhere((state) => state.currentQueueId == 'c');
    player.playPrevious();
    await previous.timeout(const Duration(seconds: 2));
    expect(player.state.playedVideos, ['b']);
    expect(player.state.playQueue, ['a']);
  });

  test('a failed last queue item remains selected and can be retried',
      () async {
    final previousService = service;
    final pending = _PendingMetadataService();
    service = pending;
    addTearDown(() => service = previousService);
    await settings.setRepeatMode(PlayerRepeat.noRepeat);
    await player.playVideo([videos.first, const Video(videoId: 'b')]);

    final selection = player.selectQueueOccurrence('b');
    await pending.started.future.timeout(const Duration(seconds: 2));
    pending.response.completeError(StateError('Cannot load this video'));
    await selection;

    expect(player.state.currentQueueId, 'b');
    expect(player.state.videos.map(playbackQueueId), ['a', 'b']);
    expect(player.state.playedVideos, ['a']);
    expect(player.state.playQueue, isEmpty);
    expect(player.state.mediaEvent.state, MediaState.error);
    expect(player.state.isPlaying, isFalse);

    final retry = _PendingMetadataService();
    service = retry;
    final playback = player.retryCurrentVideo();
    await retry.started.future.timeout(const Duration(seconds: 2));
    retry.response.complete(videos[1]);
    await playback;
    expect(player.state.currentlyPlaying?.adaptiveFormats, isEmpty);
  });

  test('a repeated audio completion does not bypass the sleep timer', () async {
    await player.playOfflineVideos(offlineSongs.take(2).toList());
    player.setEvent(
        const MediaEvent(state: MediaState.playing, type: MediaEventType.play));
    player.sleepAtEndOfTrack();
    expect(player.state.hasTimer, isTrue);

    const completed = MediaEvent(state: MediaState.completed);
    player.setEvent(completed);
    expect(player.state.hasTimer, isFalse);
    expect(player.requestedPlaying, isFalse);
    // just_audio publishes completed again when Pause changes playing.
    player.setEvent(completed);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(player.state.currentQueueId, 'saved-a');
    expect(player.state.playQueue, ['saved-b']);
    expect(player.state.isPlaying, isFalse);
  });

  test('Music queue can select another song after a metadata failure',
      () async {
    final previousService = service;
    final pending = _PendingMetadataService();
    service = pending;
    addTearDown(() => service = previousService);
    const music = MusicMetadata(title: 'Song', artist: 'Artist');
    await player.playVideo([
      videos.first.copyWith(musicMetadata: music),
      const Video(videoId: 'b', musicMetadata: music),
      videos.last.copyWith(musicMetadata: music),
    ], audio: true);

    final selection = player.selectQueueOccurrence('b');
    await pending.started.future;
    await db.upsertDownload(offlineSongs[2]);
    final switching = player.state;
    expect(player.canAddMusicDownloadsToQueue, isFalse);
    expect(
        await player
            .addMusicDownloadsToQueue([offlineSongs[2]], isCurrent: () => true),
        isFalse);
    expect(player.state, same(switching));
    pending.response.completeError(StateError('Cannot load this song'));
    await selection;
    expect(player.state.currentQueueId, 'a');
    expect(player.state.playQueue, ['b', 'c']);
    final failed = player.musicSelectionFeedback.value!;
    expect(failed.occurrence.id, 'b');
    expect(failed.failed, isTrue);

    await player.selectQueueOccurrence('c');
    expect(player.state.currentQueueId, 'c');
    expect(player.state.playedVideos, ['a', 'b']);
    expect(player.state.playQueue, isEmpty);
  });

  void foregroundForSkipNotice() {
    final binding = TestWidgetsFlutterBinding.instance;
    final previous = binding.lifecycleState;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() {
      if (previous == null) {
        binding.resetInternalState();
      } else {
        binding.handleAppLifecycleStateChanged(previous);
      }
    });
  }

  group('skip unavailable songs during autoplay', () {
    late _AdjacentService catalog;
    final unavailable = InvidiousServiceError('Video unavailable',
        statusCode: 404, errorCode: 'Video unavailable');

    setUp(() {
      final original = service;
      service = catalog = _AdjacentService();
      addTearDown(() => service = original);
      foregroundForSkipNotice();
    });

    Future<void> open(List<String> ids,
        {Set<String> needsMetadata = const {}, int? startIndex}) async {
      await player.playVideo([
        for (final id in ids)
          Video(
            videoId: id,
            musicMetadata: MusicMetadata(title: id, artist: 'Artist'),
            formatStreams: needsMetadata.contains(id) ? null : const [],
            adaptiveFormats: needsMetadata.contains(id) ? null : const [],
          ),
      ], audio: true, fromMusic: true, startIndex: startIndex);
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
    }

    Future<void> waitFor(bool Function(PlayerState) matches) async {
      if (!matches(player.state)) {
        await player.stream
            .firstWhere(matches)
            .timeout(const Duration(seconds: 3));
      }
    }

    bool failCurrent() => player.trySkipUnavailableMusicOccurrence(
        generation: player.backendPlaybackGeneration,
        occurrenceId: player.state.currentQueueId!);

    bool failStalledSong() => player.trySkipStalledMusicOccurrence(
        generation: player.backendPlaybackGeneration,
        occurrenceId: player.state.currentQueueId!);

    testWidgets(
        'a stall notice lets taps through and disappears after three seconds',
        (tester) async {
      await tester.runAsync(() => open(['a', 'b'], startIndex: 0));
      var taps = 0;
      await tester.pumpWidget(BlocProvider<PlayerCubit>.value(
          value: player,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Stack(children: [
              GestureDetector(
                  behavior: HitTestBehavior.opaque, onTap: () => taps++),
              const MusicSkipNotice(),
            ]),
          )));
      final notice = find.text('Skipped a song because playback stalled.');
      expect(notice, findsNothing);
      expect(failStalledSong(), isTrue);
      await tester.pump();
      expect(notice, findsOneWidget);
      await tester.tapAt(tester.getCenter(notice));
      expect(taps, 1);
      await tester.pump(const Duration(seconds: 3));
      expect(notice, findsNothing);
      // No native decoder in this fixture reports the successor's first audio.
      await tester.pump(const Duration(seconds: 20));
    });

    test('a deliberate skip and a failed final song need no skip notice',
        () async {
      await open(['a', 'b']);
      player.playNext();
      await waitFor((s) => s.currentQueueId == 'b');
      expect(player.musicSkipNotice.value, isNull);
      expect(failCurrent(), isFalse);
      expect(player.musicSkipNotice.value, isNull);
    });

    test('a verified stall advances an explicitly started and resumed queue',
        () async {
      await open(['a', 'b'], startIndex: 0);
      player.pause();
      expect(failStalledSong(), isFalse);
      expect(player.isMusicQueueOccurrenceUnavailable('a'), isFalse);
      player.play();
      expect(player.canSkipUnavailablePlaylistOccurrence, isFalse);

      expect(failStalledSong(), isTrue);
      await waitFor((s) => s.currentQueueId == 'b');
      expect(player.state.playedVideos, ['a']);
      expect(player.isMusicQueueOccurrenceUnavailable('a'), isTrue);
    });

    test(
        'a stall on the only song leaves the song eligible for an explicit Retry',
        () async {
      await open(['a'], startIndex: 0);
      await settings.setRepeatMode(PlayerRepeat.repeatAll);

      expect(failStalledSong(), isFalse);
      expect(player.isMusicQueueOccurrenceUnavailable('a'), isFalse);
      expect(player.state.currentQueueId, 'a');
    });

    test('EOF skips a missing upload, keeps its row and allows direct Retry',
        () async {
      catalog.failures['b'] = unavailable;
      await open(['a', 'b', 'c'], needsMetadata: {'b'});
      player.setEvent(const MediaEvent(state: MediaState.completed));
      await waitFor((s) => s.currentQueueId == 'c');
      expect(player.musicSkipNotice.value, MusicSkipReason.unplayable);
      expect(catalog.requests, ['b']);
      expect(player.state.playedVideos, ['a', 'b']);
      expect(player.isMusicQueueOccurrenceUnavailable('b'), isTrue);

      await player.selectQueueOccurrence('b');
      expect(player.state.currentQueueId, 'c');
      expect(player.state.playQueue, isEmpty);
      final failed = player.musicSelectionFeedback.value!;
      expect(failed.occurrence.id, 'b');
      expect(failed.failed, isTrue);

      catalog.failures.clear();
      await player.retryMusicSelection(failed);
      expect(player.state.playQueue, ['c']);
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      expect(player.state.currentQueueId, 'b');
      expect(player.isMusicQueueOccurrenceUnavailable('b'), isFalse);
      expect(catalog.requests, ['b', 'b', 'b']);
    });

    for (final duringMetadata in [true, false]) {
      test(
          'the media session stays active while buffering past a missing song '
          '(${duringMetadata ? 'metadata' : 'decoder'})', () async {
        await player.close();
        player = _SessionPlayer(PlayerState.init(null), settings);
        player.audioSession = await AudioSession.instance;
        app_main.mediaHandler = handler = MediaHandler(player);
        if (duringMetadata) catalog.failures['b'] = unavailable;
        await open(['a', 'b', 'c'], needsMetadata: {if (duringMetadata) 'b'});
        final playing = <bool>[];
        final updates =
            handler.playbackState.listen((state) => playing.add(state.playing));
        addTearDown(updates.cancel);

        player.setEvent(const MediaEvent(state: MediaState.completed));
        expect(handler.playbackState.value.playing, isTrue);
        if (!duringMetadata) {
          await waitFor((state) => state.currentQueueId == 'b');
          expect(failCurrent(), isTrue);
        }
        await waitFor((state) => state.currentQueueId == 'c');
        expect(player.isMusicQueueOccurrenceUnavailable('b'), isTrue);

        // The incoming decoder has not yet reported audible playback. Android
        // needs to keep its foreground service through this buffering event.
        player.setEvent(const MediaEvent(state: MediaState.buffering));
        expect(handler.playbackState.value.processingState,
            AudioProcessingState.buffering);
        expect(handler.playbackState.value.playing, isTrue);

        player.setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.play));
        await Future<void>.delayed(Duration.zero);
        expect(playing, isNotEmpty);
        expect(playing, everyElement(isTrue));
      });
    }

    test('background skips never reappear on resume', () async {
      await open(['a', 'b', 'c']);
      player.playNext(userInitiated: false);
      await waitFor((s) => s.currentQueueId == 'b');
      final binding = TestWidgetsFlutterBinding.instance;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(failCurrent(), isTrue);
      await waitFor((s) => s.currentQueueId == 'c');
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(player.musicSkipNotice.value, isNull);
    });

    for (final reason in ['cooldown', 'instance outage', 'sign-in']) {
      test('$reason leaves the failed occurrence selected with Retry',
          () async {
        catalog.failures['b'] = switch (reason) {
          'cooldown' => InvidiousServiceError('Video unavailable',
              statusCode: 404,
              errorCode: 'Video unavailable',
              retryAfter: const Duration(minutes: 5)),
          'instance outage' =>
            InvidiousServiceError('Service unavailable', statusCode: 503),
          'sign-in' => InvidiousServiceError('Sign in required',
              statusCode: 403, errorCode: 'Sign in required'),
          _ => unavailable,
        };
        await open(['a', 'b', 'c'], needsMetadata: {'b', 'c'});
        player.setEvent(const MediaEvent(state: MediaState.completed));
        await waitFor((s) =>
            s.currentQueueId == 'b' && s.mediaEvent.state == MediaState.error);
        expect(catalog.requests, ['b']);
        expect(player.musicSkipNotice.value, isNull);
        expect(player.state.playQueue, ['c']);
      });
    }

    test('Next skips over an unavailable song and retains its row', () async {
      catalog.failures['b'] = unavailable;
      await open(['a', 'b', 'c'], needsMetadata: {'b'});
      player.playNext();
      await waitFor((s) => s.currentQueueId == 'c');
      expect(player.state.playedVideos, ['a', 'b']);
      expect(player.isMusicQueueOccurrenceUnavailable('b'), isTrue);
      expect(catalog.requests, ['b']);
    });

    test('pausing while metadata loads cancels the pending automatic skip',
        () async {
      final held = catalog.blocked['b'] = Completer<void>();
      catalog.failures['b'] = unavailable;
      await open(['a', 'b', 'c'], needsMetadata: {'b'});
      player.setEvent(const MediaEvent(state: MediaState.completed));
      expect(player.openingMusicEntry?.videoId, 'b');
      player.pause();
      held.complete();
      await waitFor((s) =>
          s.currentQueueId == 'b' && s.mediaEvent.state == MediaState.error);
      expect(player.state.playQueue, ['c']);
      expect(player.intendsPlayback, isFalse);
    });

    test(
        'stale errors and a second occurrence of a song have independent identities',
        () async {
      await open(['a', 'b', 'b']);
      final ids = player.state.videos.map(playbackQueueId).toList();
      player.playNext(userInitiated: false);
      await waitFor((s) => s.currentQueueId == ids[1]);
      final generation = player.backendPlaybackGeneration;
      expect(failCurrent(), isTrue);
      await waitFor((s) => s.currentQueueId == ids[2]);
      expect(
          player.trySkipUnavailableMusicOccurrence(
              generation: generation, occurrenceId: ids[2]),
          isFalse);
      expect(
          player.trySkipUnavailableMusicOccurrence(
              generation: player.backendPlaybackGeneration,
              occurrenceId: ids[1]),
          isFalse);
      expect(player.isMusicQueueOccurrenceUnavailable(ids[1]), isTrue);
      expect(player.isMusicQueueOccurrenceUnavailable(ids[2]), isFalse);
      expect(player.state.videos.map(playbackQueueId), ids);
    });

    test('autoplay continues in the current shuffle order', () async {
      await settings.setShuffle(true);
      await open(['a', 'b', 'c', 'd']);
      final upcoming = player.state.playQueue.toList();
      expect(upcoming, hasLength(3));
      player.playNext(userInitiated: false);
      await waitFor((s) => s.currentQueueId == upcoming.first);
      expect(failCurrent(), isTrue);
      await waitFor((s) => s.currentQueueId == upcoming[1]);
      expect(player.state.playQueue, [upcoming.last]);
    });

    test('a fresh queue can reuse the ID of a previously failed occurrence',
        () async {
      await open(['a', 'b', 'c']);
      player.playNext(userInitiated: false);
      await waitFor((s) => s.currentQueueId == 'b');
      expect(failCurrent(), isTrue);
      await waitFor((s) => s.currentQueueId == 'c');
      expect(player.isMusicQueueOccurrenceUnavailable('b'), isTrue);

      await open(['a', 'b']);
      expect(player.isMusicQueueOccurrenceUnavailable('b'), isFalse);
      expect(player.musicSkipNotice.value, isNull);
      player.setEvent(const MediaEvent(state: MediaState.completed));
      await waitFor((s) => s.currentQueueId == 'b');
    });

    test('repeat-all stops once every occurrence has failed', () async {
      await settings.setRepeatMode(PlayerRepeat.repeatAll);
      await open(['a', 'b']);
      player.playNext(userInitiated: false);
      await waitFor((s) => s.currentQueueId == 'b');
      expect(failCurrent(), isTrue);
      await waitFor((s) => s.currentQueueId == 'a');
      expect(failCurrent(), isFalse);
      expect(player.state.currentQueueId, 'a');
      expect(player.state.videos.map(playbackQueueId), ['a', 'b']);
    });

    test('repeat-one advances past an unavailable occurrence', () async {
      await open(['a', 'b', 'c']);
      player.playNext(userInitiated: false);
      await waitFor((s) => s.currentQueueId == 'b');
      await settings.setRepeatMode(PlayerRepeat.repeatOne);
      expect(failCurrent(), isTrue);
      await waitFor((s) => s.currentQueueId == 'c');
      expect(settings.state.playerRepeatMode, PlayerRepeat.repeatOne);
    });

    test('consecutive terminal failures stop at the end of the queue',
        () async {
      final ids = List.generate(12, (i) => 'song-$i');
      await open(ids);
      final notices = <MusicSkipReason?>[];
      player.musicSkipNotice
          .addListener(() => notices.add(player.musicSkipNotice.value));
      player.playNext(userInitiated: false);
      await waitFor((s) => s.currentQueueId == ids[1]);
      var index = 1;
      while (index < ids.length - 1 && failCurrent()) {
        index++;
        await waitFor((s) => s.currentQueueId == ids[index]);
      }
      expect(index, ids.length - 1);
      expect(failCurrent(), isFalse);
      expect(player.state.playQueue, isEmpty);
      expect(notices, [MusicSkipReason.unplayable]);
    });
  });

  group('adjacent Music preparation', () {
    late MusicPrefetchNetworkPolicy policy;
    late _AdjacentService catalog;
    late Service original;
    late List<IdedVideo> ready;

    void remember(List<IdedVideo> items) => ready = List.of(items);
    List<String> readyIds() => ready.map(playbackQueueId).toList();

    void reportFirstAudio() {
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      // These fixtures bypass the native decoder and its first-audio sample.
      if (player.state.currentlyPlaying case final mounted?) {
        player.confirmMusicStartup(mounted,
            generation: player.backendPlaybackGeneration);
      }
    }

    Future<void> until(bool Function() condition) async {
      await Future.doWhile(() async {
        if (condition()) return false;
        await Future<void>.delayed(const Duration(milliseconds: 2));
        return true;
      }).timeout(const Duration(seconds: 3));
    }

    Future<void> open(List<String> ids,
        {int index = 0,
        String? savedOnly,
        Set<String> publicIds = const {},
        Map<String, String> albumIds = const {},
        PlaylistLoadSession? loader}) async {
      final server = await db.getCurrentlySelectedServer();
      final songs = [
        for (final id in ids)
          Video(
              videoId: id,
              title: id,
              isListed: publicIds.contains(id) ? true : null,
              downloadPlaybackOnly: id == savedOnly,
              musicMetadata: MusicMetadata(
                  title: id,
                  artist: 'Artist',
                  album: 'Album',
                  albumPlaylistId: albumIds[id]))
      ];
      songs[index] = songs[index].copyWith(
          playbackConnection: BackendPlayback(server),
          playbackSourceId: Object(),
          adaptiveFormats: const [],
          formatStreams: const []);
      if (loader == null) {
        await player.playVideo(songs, audio: true, startIndex: index);
      } else {
        await player.playPlaylist(songs,
            reference: loader.reference!,
            playlistLoader: loader,
            audio: true,
            startIndex: index);
      }
      reportFirstAudio();
    }

    setUp(() async {
      await player.close();
      policy = MusicPrefetchNetworkPolicy()
        ..value = MusicPrefetchAdmission.allowed;
      player = _SessionPlayer(PlayerState.init(null), settings,
          musicPrefetchNetworkPolicy: policy);
      player.audioSession = await AudioSession.instance;
      app_main.mediaHandler = handler = MediaHandler(player);
      original = service;
      service = catalog = _AdjacentService();
      ready = [];
      player.addAdjacentMusicListener(remember);
    });

    tearDown(() {
      player.removeAdjacentMusicListener(remember);
      for (final held in catalog.blocked.values) {
        if (!held.isCompleted) held.complete();
      }
      service = original;
    });

    for (final inheritedZone in [false, true]) {
      test(
          'explicit Music Retry gets a fresh budget (inherited: $inheritedZone)',
          () async {
        service = catalog = _ScopedAdjacentService();
        var elapsed = Duration.zero;
        final expired = MusicStartupBudget(elapsed: () => elapsed);
        final song = Video(
            videoId: 'a',
            musicMetadata:
                const MusicMetadata(title: 'Song', artist: 'Artist'));
        await expired.run(() => player.playVideo([song], audio: true));
        player.showBigPlayer();
        expect(player.canReloadCurrentVideo, isTrue);
        expect(player.musicStartupBudgetFor(player.state.currentlyPlaying),
            same(expired));
        elapsed = expired.deadline;
        expect(
            expired.reserveRequest, throwsA(isA<MusicStartupBudgetExceeded>()));
        player.setEvent(const MediaEvent(state: MediaState.error));
        final requests = <MusicStartupBudget>[];
        catalog.requests.clear();
        catalog.onRequest = () {
          final budget = MusicStartupBudget.current!;
          requests.add(budget);
          budget.reserveRequest();
        };

        if (inheritedZone) {
          await expired.run(player.retryCurrentVideo);
        } else {
          await player.retryCurrentVideo();
        }
        final retried =
            player.musicStartupBudgetFor(player.state.currentlyPlaying)!;
        expect(catalog.requests, ['a']);
        expect(requests, [retried]);
        expect(retried, isNot(same(expired)));
        expect(retried.reserveRequest, returnsNormally);
      });
    }

    Future<void> configurePreparation(MusicPreparationStatus status) async {
      final platform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = platform);
      await settings.setRepeatMode(PlayerRepeat.noRepeat);
      await settings.setMusicQueuePrefetchCount(1);
      final server = await db.getCurrentlySelectedServer();
      service = catalog = _RefreshOpeningService((id) {
        if (id == 'b' && status == MusicPreparationStatus.failed) {
          throw InvidiousServiceError('Preparation failed', statusCode: 500);
        }
        return Video(
            videoId: id,
            adaptiveFormats: const [],
            formatStreams: const [],
            playbackConnection: BackendPlayback(server));
      });
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const proxy = MethodChannel('videre/proxy');
      messenger.setMockMethodCallHandler(proxy, (call) async {
        if (call.method == 'musicOpening') return 'missing';
        throw MissingPluginException();
      });
      addTearDown(() => messenger.setMockMethodCallHandler(proxy, null));
      player.awaitMusicStandby = (_) async => false;
      if (status == MusicPreparationStatus.waitingForWifi) {
        policy.value = MusicPrefetchAdmission.waitingForWifi;
      }
    }

    for (final status in [
      MusicPreparationStatus.failed,
      MusicPreparationStatus.openingFailed,
      MusicPreparationStatus.waitingForWifi,
    ]) {
      test('automatic Music handoff with preparation status $status', () async {
        await configurePreparation(status);
        foregroundForSkipNotice();
        await open(['a', 'b', 'c']);
        player.setMusicOpeningPlaybackReady(true);
        await until(
            () => player.musicQueuePreparationStatuses.value['b'] == status);
        expect(player.state.currentQueueId, 'a');
        expect(player.state.playQueue, ['b', 'c']);
        expect(player.state.isPlaying, isTrue);

        catalog.requests.clear();
        player.setEvent(const MediaEvent(state: MediaState.completed));
        await until(() => player.state.currentQueueId != 'a');
        final successor = status.canRetry ? 'c' : 'b';
        expect(player.state.currentQueueId, successor);
        expect(player.musicSkipNotice.value,
            status.canRetry ? MusicSkipReason.unplayable : null);
        expect(catalog.requests.first, successor);
        expect(player.state.playedVideos, status.canRetry ? ['a', 'b'] : ['a']);
      });
    }

    test('manual Next retries a failed Music preparation after EOF', () async {
      await configurePreparation(MusicPreparationStatus.failed);
      await open(['a', 'b']);
      player.setMusicOpeningPlaybackReady(true);
      await until(() =>
          player.musicQueuePreparationStatuses.value['b'] ==
          MusicPreparationStatus.failed);

      player.setEvent(const MediaEvent(state: MediaState.completed));
      expect(player.state.currentQueueId, 'a');
      expect(handler.playbackState.value.processingState,
          AudioProcessingState.completed);
      catalog.requests.clear();

      player.playNext();
      await until(() => player.state.currentQueueId == 'b');
      expect(catalog.requests, ['b']);
      expect(player.state.playedVideos, ['a']);
    });

    test('Music page error ends EOF waiting behind a failed preparation',
        () async {
      await configurePreparation(MusicPreparationStatus.failed);
      final pageResponse = Completer<http.Response>();
      final playlistClient = MockClient((_) => pageResponse.future);
      addTearDown(() {
        if (!pageResponse.isCompleted) {
          pageResponse.complete(http.Response('Page unavailable', 503));
        }
        playlistClient.close();
      });
      final reference = PlaylistReference(
          kind: PlaylistSourceKind.public,
          playlistId: 'PLpreparation',
          profileId: db.profileId);
      final loader = PlaylistLoadSession(
          playlist: Playlist(
              title: 'Paged songs',
              playlistId: reference.playlistId,
              author: 'Artist',
              videoCount: 3,
              videos: const []),
          database: db,
          reference: reference,
          playlistService: Service(httpClient: playlistClient));
      await open(['a', 'b'], loader: loader);
      final currentId = player.state.currentQueueId;
      final nextId = player.state.playQueue.single;
      player.setMusicOpeningPlaybackReady(true);
      await until(() =>
          player.musicQueuePreparationStatuses.value[nextId] ==
          MusicPreparationStatus.failed);
      expect(player.playlistComplete, isFalse);

      player.setEvent(const MediaEvent(state: MediaState.completed));
      expect(handler.playbackState.value.processingState,
          AudioProcessingState.buffering);
      expect(handler.playbackState.value.playing, isTrue);

      pageResponse.complete(http.Response('Page unavailable', 503));
      await until(() => player.playlistLoadingError != null);
      expect(player.state.currentQueueId, currentId);
      expect(player.state.playQueue, [nextId]);
      expect(handler.playbackState.value.processingState,
          AudioProcessingState.completed);
      expect(handler.playbackState.value.playing, isFalse);
    });

    for (final deadline in ['error', 'account', 'none']) {
      test('NerdVPN limits defer the full Music window (deadline: $deadline)',
          () async {
        final platform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        const selected =
            Server(url: 'https://invidious.nerdvpn.de', id: 'limited');
        await db.upsertServer(selected);
        await db.useServer(selected);
        DateTime soon() =>
            DateTime.now().toUtc().add(const Duration(milliseconds: 800));
        service = catalog = _RateLimitedPreparationService(
            () => deadline == 'error' ? soon() : null);
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const proxy = MethodChannel('videre/proxy');
        const access = MethodChannel('videre/nerdvpn_access');
        var accountReads = 0;
        messenger.setMockMethodCallHandler(proxy, (call) async {
          if (call.method == 'musicOpening') return 'missing';
          throw MissingPluginException();
        });
        messenger.setMockMethodCallHandler(access, (call) async {
          expect(call.method, 'status');
          accountReads++;
          return <String, Object?>{
            'state': 'rateLimited',
            if (deadline == 'account') 'retryAt': soon().toIso8601String()
          };
        });
        player.awaitMusicStandby = (_) async => false;
        try {
          await open(['a', 'b', 'c', 'd']);
          player.setMusicOpeningPlaybackReady(true);
          final status = player.musicQueuePreparationStatuses;
          await until(() =>
              status.value['d'] == MusicPreparationStatus.waitingForInstance);
          expect(status.value['b'], MusicPreparationStatus.waitingForInstance);
          expect(status.value['c'], MusicPreparationStatus.waitingForInstance);
          expect(catalog.requests, ['b']);
          expect(accountReads, deadline == 'error' ? 0 : 1);
          player.prepareUpcomingMusic();
          await Future<void>.delayed(const Duration(milliseconds: 30));
          expect(catalog.requests, ['b']);
          if (deadline != 'none') {
            await until(() => catalog.requests.length == 2);
            expect(catalog.requests, ['b', 'b']);
          }
        } finally {
          player.setMusicOpeningPlaybackReady(false);
          player.removeAdjacentMusicListener(remember);
          player.awaitMusicStandby = null;
          messenger.setMockMethodCallHandler(access, null);
          messenger.setMockMethodCallHandler(proxy, null);
          debugDefaultTargetPlatformOverride = platform;
        }
      });
    }

    for (final separateMusicAccount in [false, true]) {
      test(
          'a fully cached next song opens on its Music account (separate: $separateMusicAccount)',
          () async {
        final previous = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final current = await db.getCurrentlySelectedServer();
        final music = separateMusicAccount
            ? const Server(url: 'https://music.example', id: 'music')
            : current;
        if (separateMusicAccount) {
          await db.upsertServer(music);
          await InstanceActivityPreferences.save(
              db,
              InstanceActivity.music,
              InstanceActivityPreference(
                  primaryChoice: InstanceActivityPreferences.choiceId(music)));
        }
        const channel = MethodChannel('videre/proxy');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'musicOpening':
              return call.arguments['accountId'] == music.accountId &&
                      call.arguments['contentId'] == 'b'
                  ? 'complete'
                  : 'missing';
            case 'cachedMusicSongs':
              return [
                {
                  'videoId': 'b',
                  'title': 'b',
                  'artist': 'Artist',
                  'rendition': 'a' * 64,
                  'lengthSeconds': 30
                }
              ];
            case 'playbackCacheStatus':
              return {'enabled': true, 'supported': true};
            default:
              throw MissingPluginException();
          }
        });
        player.awaitMusicStandby = (_) async => true;
        policy.value = MusicPrefetchAdmission.waitingForWifi;
        try {
          await open(['a', 'b'], publicIds: {'b'});
          player.setMusicOpeningPlaybackReady(true);
          await until(() => ready
              .any((e) => e is Video && CachedMusicPlayback.of(e) != null));
          final staged =
              ready.whereType<Video>().singleWhere((e) => e.videoId == 'b');
          Future<void> verifyDecoder(Video video) async {
            final plan = await resolveAudioPlaybackSources(
                video: video,
                offlineVideo: null,
                sessionId: 'next',
                isCurrent: () => true);
            expect((plan!.sources.single as ProgressiveAudioSource).uri.scheme,
                'videre-cache');
            expect(
                CachedMusicPlayback.of(video)!.owner, cachedMusicOwner(music));
          }

          await verifyDecoder(staged);
          player.setEvent(const MediaEvent(state: MediaState.completed));
          await until(() => player.state.currentQueueId == 'b');
          final playing = player.state.currentlyPlaying!;
          await verifyDecoder(playing);
          final liked = MusicLibraryEntry.tryParseLikedSong(
                  MusicLibraryEntry.song(catalogMusicVideoForPlayback(playing)!)
                      .toJson())!
              .toVideo();
          expect(liked.canRoutePublicly, isTrue);
          expect(liked.watchSource, isNull);
          expect((await db.getCurrentlySelectedServer()).accountId,
              current.accountId);
          expect(catalog.requests.where((id) => id == 'b'), isEmpty);
          final saved = PlaybackSession(
              videos: [staged],
              currentId: playbackQueueId(staged),
              seconds: 7,
              audio: true);
          await db.saveSetting(
              SettingsValue(playbackSessionSetting, saved.encode()));
          final restored = player.savedSession;
          expect(restored?.seconds, 7);
          await verifyDecoder(restored!.videos.single);
          if (separateMusicAccount) {
            final replaced = music.copyWith(url: '${music.url}/replaced');
            await db.upsertServer(replaced);
            expect(player.savedSession, isNull);
            await expectLater(
                resolveAudioPlaybackSources(
                    video: staged,
                    offlineVideo: null,
                    sessionId: 'replaced',
                    isCurrent: () => true),
                throwsStateError);

            await db.deleteServer(replaced);
            await InstanceActivityPreferences.save(
                db,
                InstanceActivity.music,
                InstanceActivityPreference(
                    primaryChoice:
                        InstanceActivityPreferences.choiceId(current)));
            final replay = _ScopedAdjacentService();
            service = replay;
            await player.playVideo([liked], audio: true);
            expect(replay.requests, ['b']);
            final reopened = player.state.currentlyPlaying!;
            expect(reopened.videoId, 'b');
            expect(reopened.playbackConnection?.server.accountId,
                current.accountId);
            expect(CachedMusicPlayback.of(reopened), isNull);
          }
        } finally {
          player.setMusicOpeningPlaybackReady(false);
          player.awaitMusicStandby = null;
          messenger.setMockMethodCallHandler(channel, null);
          debugDefaultTargetPlatformOverride = previous;
        }
      });
    }

    for (final proof in ['complete', 'buffered']) {
      test('adjacent standby only pins the proven complete rendition ($proof)',
          () async {
        final platform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        await settings.setMusicQueuePrefetchCount(1);
        final server = await db.getCurrentlySelectedServer();
        service = catalog = _RefreshOpeningService((id) => Video(
              videoId: id,
              title: id,
              musicMetadata: MusicMetadata(title: id, artist: 'Artist'),
              isListed: true,
              lengthSeconds: 8,
              adaptiveFormats: [
                AdaptiveFormat.fromJson({
                  'url': '${server.url}/videoplayback?id=$id&itag=140',
                  'itag': '140',
                  'type': 'audio/mp4',
                  'bitrate': '128000',
                  'clen': '1048576',
                  'lmt': '1',
                  'projectionType': 'RECTANGULAR',
                }),
              ],
              formatStreams: const [],
              playbackConnection: BackendPlayback(server),
            ));
        const channel = MethodChannel('videre/proxy');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final proofs = <MethodCall>[];
        final remote = <String>[];
        player.awaitMusicStandby = (entry) async {
          remote.add(entry.videoId);
          return true;
        };
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'musicOpening':
              return 'missing';
            case 'warmMusicOpening':
              proofs.add(call);
              return proof;
            case 'playbackCacheStatus':
              return {'enabled': true, 'supported': true};
            default:
              throw MissingPluginException();
          }
        });
        try {
          const next = 'abcdefghijk';
          await open(['first', next], publicIds: {next});
          player.setMusicOpeningPlaybackReady(true);
          final statuses = player.musicQueuePreparationStatuses;
          final expected = proof == 'complete'
              ? MusicPreparationStatus.offline
              : MusicPreparationStatus.buffered;
          await until(() => statuses.value[next] == expected);
          expect(remote, [next]);
          final probe = proofs.single.arguments as Map;
          expect(probe['cacheOnly'], isTrue);
          final selected = probe['playbackCache'] as Map;
          expect(selected['contentId'], next);
          expect(selected['accountId'], server.accountId);
          final staged = ready
              .whereType<Video>()
              .singleWhere((song) => song.videoId == next);
          final pin = CachedMusicPlayback.of(staged);
          if (proof == 'complete') {
            expect(pin?.owner, cachedMusicOwner(server));
            expect(pin?.currentRangesOnly, isTrue);
          } else {
            expect(pin, isNull);
          }
        } finally {
          player.setMusicOpeningPlaybackReady(false);
          player.awaitMusicStandby = null;
          messenger.setMockMethodCallHandler(channel, null);
          debugDefaultTargetPlatformOverride = platform;
        }
      });
    }

    test('blocked network still probes unresolved songs and sees eviction',
        () async {
      final oldPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const channel = MethodChannel('videre/proxy');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final cache = {'b': 'buffered', 'c': 'complete'};
      final probes = <String>[];
      final remoteWarms = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'musicOpening':
            final id = call.arguments['contentId'] as String;
            probes.add(id);
            return cache[id] ?? 'missing';
          case 'cachedMusicSongs':
            return [
              if (cache['c'] == 'complete')
                {
                  'videoId': 'c',
                  'title': 'c',
                  'artist': 'Artist',
                  'rendition': 'a' * 64,
                  'lengthSeconds': 30,
                },
            ];
          case 'warmMusicOpening':
            if (call.arguments['cacheOnly'] != true) {
              remoteWarms.add(call.arguments);
            }
            return 'missing';
          case 'playbackCacheStatus':
            return {'enabled': true, 'supported': true};
          default:
            throw MissingPluginException();
        }
      });
      policy.value = MusicPrefetchAdmission.waitingForWifi;
      player.awaitMusicStandby = (_) async => false;
      player.isMusicStandbyBuffered = (_) => false;
      try {
        await open(['a', 'b', 'c', 'd']);
        player.setMusicOpeningPlaybackReady(true);
        final statuses = player.musicQueuePreparationStatuses;
        await until(
            () => statuses.value['d'] == MusicPreparationStatus.waitingForWifi);
        expect(statuses.value['b'], MusicPreparationStatus.buffered);
        expect(statuses.value['c'], MusicPreparationStatus.offline);
        expect(probes, containsAllInOrder(['b', 'c', 'd']));
        expect(catalog.requests, isEmpty);
        expect(remoteWarms, isEmpty);

        cache.remove('c');
        player.prepareUpcomingMusic();
        await until(
            () => statuses.value['c'] == MusicPreparationStatus.waitingForWifi);
        expect(catalog.requests, isEmpty);
        expect(remoteWarms, isEmpty);
      } finally {
        player.setMusicOpeningPlaybackReady(false);
        player.awaitMusicStandby = null;
        player.isMusicStandbyBuffered = null;
        player.removeAdjacentMusicListener(remember);
        messenger.setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = oldPlatform;
      }
    });

    test('retry admits only the download owned by the chosen Music account',
        () async {
      final platform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = platform);
      final defaultAccount = await db.getCurrentlySelectedServer();
      const music = Server(id: 'music', url: 'https://music.example');
      await db.upsertServer(music);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(music)));
      final digest = 'a' * 64;
      Future<void> saveFor(Server server) async {
        final audio = AdaptiveFormat.fromJson({
          'url': '${server.url}/videoplayback?itag=140',
          'itag': '140',
          'type': 'audio/mp4; codecs="mp4a.40.2"',
          'encoding': 'mp4a.40.2',
          'clen': '4096',
          'lmt': '1',
          'projectionType': 'RECTANGULAR',
        });
        final provenance = DownloadPlaybackProvenance.create(
            video: Video(videoId: 'b', adaptiveFormats: [audio]),
            server: server,
            audioOnly: true,
            container: DownloadContainer.mp4,
            audio: audio,
            byteLength: 4096,
            sha256: digest)!;
        await db.upsertDownload(offlineSongs.last.copyWith(
            videoId: 'b',
            accountId: server.accountId,
            folderUri: 'content://files/tree/music',
            storageUri: 'content://files/document/${server.accountId}',
            container: DownloadContainer.mp4,
            playbackProvenance: provenance));
      }

      const storage = MethodChannel('videre/download_storage');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final probed = <String>[];
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method != 'probeMusicFiles') throw MissingPluginException();
        final file = (call.arguments['files'] as List).single as Map;
        expect(file['expectedSha256'], digest);
        probed.add(file['uri'] as String);
        return {
          'b': {'identity': 'b' * 64, 'byteLength': 4096}
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      policy.value = MusicPrefetchAdmission.waitingForWifi;
      player.awaitMusicStandby = (_) async => false;
      await saveFor(defaultAccount);
      await open(['a', 'b'], publicIds: {'b'});
      player.setMusicOpeningPlaybackReady(true);
      final statuses = player.musicQueuePreparationStatuses;
      await until(
          () => statuses.value['b'] == MusicPreparationStatus.waitingForWifi);
      expect(probed, isEmpty);

      await saveFor(music);
      player.prepareUpcomingMusic();
      await until(() => statuses.value['b'] == MusicPreparationStatus.offline);
      final staged = ready.whereType<Video>().single;
      final record = admittedMusicDownload(staged)!;
      expect(jsonEncode(record), jsonEncode(db.getDownloadByVideoId('b')));
      expect(probed, [record.storageUri]);
      final plan = await resolveAudioPlaybackSources(
          video: staged,
          offlineVideo: null,
          sessionId: 'standby',
          isCurrent: () => true);
      final source = plan!.sources.single as ProgressiveAudioSource;
      expect(source.uri.toString(), record.storageUri);
      expect(source.playbackCache?['accountId'], music.accountId);
      expect((await db.getCurrentlySelectedServer()).accountId,
          defaultAccount.accountId);
      expect(catalog.requests, isEmpty);
    });

    test('prefetch opens a better equivalent for a playable liked song once',
        () async {
      await configurePreparation(MusicPreparationStatus.buffered);
      const occurrence = 'liked-copy';
      const liked = Video(
          videoId: 'original001',
          title: 'Same song',
          isListed: true,
          lengthSeconds: 180,
          musicMetadata: MusicMetadata(title: 'Same song', artist: 'Artist'));
      await MusicLibraryService.forProfile(db, db.profileId)
          .setSongLiked(MusicLibraryEntry.song(liked), liked: true);
      final server = await db.getCurrentlySelectedServer();
      Video upload(String id) => liked.copyWith(
              videoId: id,
              playbackConnection: BackendPlayback(server,
                  backendRetries: PlaybackInstanceFallback.backendRetries(db)),
              formatStreams: const [],
              adaptiveFormats: [
                AdaptiveFormat.fromJson({
                  'url': '${server.url}/videoplayback?id=$id&itag=140',
                  'itag': '140',
                  'type': 'audio/mp4',
                  'bitrate': '128000',
                  'clen': '3000000',
                  'lmt': '1',
                  'projectionType': 'RECTANGULAR',
                }),
              ]);
      service = catalog = _RefreshOpeningService(upload);
      final preferred = upload('alternate01');
      final matcher = _MatchedUploadCatalog(preferred);
      final previous = musicCatalogService;
      musicCatalogService = matcher;
      final openings = <Video>[];
      player.awaitMusicStandby = (entry) async {
        openings.add(entry as Video);
        return true;
      };
      try {
        await player.playVideo([
          upload('playing'),
          liked.copyWith(queueEntryId: occurrence),
        ], audio: true);
        reportFirstAudio();
        player.setMusicOpeningPlaybackReady(true);
        final statuses = player.musicQueuePreparationStatuses;
        await until(() =>
            statuses.value[occurrence] == MusicPreparationStatus.buffered);
        expect(catalog.requests, [liked.videoId]);
        final (original, route) = matcher.savedRequests.single;
        expect(route, server);
        expect(original.videoId, liked.videoId);
        expect(original.adaptiveFormats, hasLength(1));
        expect(matcher.requests, isEmpty);
        expect(playbackQueueId(openings.single), occurrence);
        expect(musicTimelineId(openings.single), preferred.videoId);
        expect(player.state.playQueue, [occurrence]);
        expect(player.state.videos.last.videoId, liked.videoId);

        player.setEvent(const MediaEvent(state: MediaState.completed));
        await until(() => player.state.currentQueueId == occurrence);
        final playing = player.state.currentlyPlaying!;
        expect(playing.videoId, liked.videoId);
        expect(
            playing.playbackSourceId, same(openings.single.playbackSourceId));
        expect(catalog.requests, [liked.videoId]);
        expect(matcher.savedRequests, hasLength(1));
        expect(matcher.requests, isEmpty);
      } finally {
        player.setMusicOpeningPlaybackReady(false);
        player.awaitMusicStandby = null;
        musicCatalogService = previous;
      }
    });

    Future<void> prepareAlternate({
      bool retryFirst = false,
      bool changePolicy = false,
      bool adjacent = false,
      bool multipleRenditions = false,
      bool companionRendition = false,
      bool companionOnly = false,
      bool noRenditions = false,
      bool incompleteMetadata = false,
      bool backendFallback = false,
      bool backupInstance = false,
    }) async {
      final oldPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const channel = MethodChannel('videre/proxy');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = oldPlatform;
      });
      var server = await db.getCurrentlySelectedServer();
      const companion = 'https://media.example';
      final useCompanion = companionRendition || companionOnly;
      if (useCompanion) {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'setMediaCompanionOrigins');
          return null;
        });
        server =
            await db.setMediaCompanionOrigin(server, companion, enabled: true);
      }
      if (backendFallback) {
        final selector = BackendSelector(
            'ROUTE',
            const [
              BackendOption('initial', 'Initial'),
              BackendOption('second', 'Second'),
            ],
            automaticFallback: true);
        server = selector.withSelection(server, 'initial');
        await db.upsertServer(server);
      }
      ActivityInstanceRoute? route;
      if (backupInstance) {
        const backup =
            Server(id: 'prefetch-backup', url: 'https://backup.test');
        await db.upsertServer(backup);
        await InstanceActivityPreferences.save(
            db,
            InstanceActivity.music,
            InstanceActivityPreference(
                backups: [InstanceActivityPreferences.choiceId(backup)]));
        route = await ActivityInstanceRoute.resolve(db, InstanceActivity.music,
            publicContent: true);
      }
      const originalId = 'original001';
      final originalRenditions = [
        if (!noRenditions && !companionOnly) 140,
        if (multipleRenditions || useCompanion) 251,
      ];
      final deferToPlayback = multipleRenditions ||
          useCompanion ||
          incompleteMetadata ||
          backendFallback ||
          backupInstance;
      Video upload(String id) {
        final incomplete = incompleteMetadata && id == originalId;
        final connection = BackendPlayback(server,
            activityRoute: route,
            backendRetries: PlaybackInstanceFallback.backendRetries(db));
        return Video(
          videoId: id,
          isListed:
              backendFallback || backupInstance || incomplete ? true : null,
          lengthSeconds: incomplete ? 0 : 180,
          dashUrl: incomplete ? '${server.url}/api/manifest/dash/id/$id' : null,
          musicMetadata:
              const MusicMetadata(title: 'Same song', artist: 'Artist'),
          playbackConnection: connection,
          backendPlayback: connection,
          formatStreams: const [],
          adaptiveFormats: [
            for (final itag in id == originalId ? originalRenditions : [140])
              AdaptiveFormat.fromJson({
                'url': '${useCompanion && itag == 251 ? companion : server.url}'
                    '/videoplayback?id=$id&itag=$itag',
                'itag': '$itag',
                'type': itag == 140 ? 'audio/mp4' : 'audio/webm',
                'bitrate': itag == 140 ? '128000' : '64000',
                'clen': '3000000',
                'lmt': '1',
                'projectionType': 'RECTANGULAR',
              }),
          ],
        );
      }

      final original =
          upload(originalId).copyWith(queueEntryId: 'song-occurrence');
      final alternate = upload('alternate01');
      final matcher = _MatchedUploadCatalog(alternate);
      if (changePolicy) {
        await settings
            .setMusicUnavailableSongAction(MusicUnavailableSongAction.skip);
      }
      if (retryFirst || deferToPlayback) {
        service = catalog = _RefreshOpeningService(upload);
      }
      if (retryFirst) matcher.available = false;
      final previousCatalog = musicCatalogService;
      musicCatalogService = matcher;
      final reads = <(String, String?)>[];
      final alternateBytes = Completer<String>();
      final alternateRequested = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'cancelMusicOpening') return null;
        if (call.method != 'warmMusicOpening') throw MissingPluginException();
        final descriptor = call.arguments['playbackCache'] as Map;
        final id = descriptor['contentId'] as String;
        if (call.arguments['cacheOnly'] == true) {
          return id == 'neighbor' ||
                  id == 'successor' ||
                  (id == alternate.videoId && alternateBytes.isCompleted)
              ? 'buffered'
              : 'missing';
        }
        final uri = Uri.parse(call.arguments['uri'] as String);
        reads.add((id, uri.queryParameters['id']));
        if (id == original.videoId) {
          throw PlatformException(code: 'MUSIC_PREFETCH_UPLOAD_UNAVAILABLE');
        }
        if (id != alternate.videoId) return 'missing';
        alternateRequested.complete();
        return await alternateBytes.future;
      });
      player.isMusicStandbyBuffered = (entry) => entry.videoId == 'neighbor';
      player.awaitMusicStandby = (entry) async {
        if (entry.videoId == 'neighbor') return true;
        final id = musicTimelineId(entry as Video);
        reads.add((id, id));
        if (id == originalId) {
          throw PlayerException(2004, 'Source unavailable', 0,
              uploadUnavailable: true);
        }
        if (id != alternate.videoId) return false;
        alternateRequested.complete();
        return await alternateBytes.future == 'buffered';
      };
      try {
        await player.playVideo([
          upload('playing'),
          if (!adjacent) upload('neighbor'),
          original,
          if (deferToPlayback) upload('successor'),
        ], audio: true);
        reportFirstAudio();
        player.setMusicOpeningPlaybackReady(true);
        final occurrence = playbackQueueId(original);
        final statuses = player.musicQueuePreparationStatuses;
        if (deferToPlayback) {
          Future<void> waitForDeferredOpening() => until(() =>
              statuses.value[occurrence] == MusicPreparationStatus.deferred);
          await waitForDeferredOpening();
          expect(matcher.requests, isEmpty);
          expect(reads,
              [if (!companionOnly && !noRenditions) (originalId, originalId)]);
          expect(player.state.currentQueueId, 'playing');
          expect(readyIds(), isNot(contains(occurrence)));

          if (!adjacent) {
            player.setEvent(const MediaEvent(state: MediaState.completed));
            await until(() => player.state.currentQueueId != 'playing');
            expect(player.state.currentQueueId, 'neighbor');
            reportFirstAudio();
            await waitForDeferredOpening();
          }
          final outgoing = player.state.currentQueueId;
          player.setEvent(const MediaEvent(state: MediaState.completed));
          await until(() => player.state.currentQueueId != outgoing);
          expect(player.state.currentQueueId, occurrence);
          expect(player.state.playQueue, ['successor']);
          expect(matcher.requests, isEmpty);
          final selected = player.state.currentlyPlaying!;
          expect(selected.videoId, originalId);
          expect(selected.playbackSourceId, isNot(isA<MusicAlternateUpload>()));
          final foreground = await resolveAudioPlaybackSources(
              video: selected,
              offlineVideo: null,
              sessionId: 'foreground',
              isCurrent: () => true);
          expect(
              foreground!.sources
                  .cast<ProgressiveAudioSource>()
                  .map((source) => source.uri.queryParameters['itag']),
              originalRenditions.map((itag) => '$itag'));
          if (useCompanion) {
            final source = foreground.sources.last as ProgressiveAudioSource;
            expect(source.uri.origin, companion);
          }
          return;
        }
        if (changePolicy) {
          Future<void> waitForSkippedPreparation() =>
              until(() => statuses.value[occurrence]?.canRetry == true);
          await waitForSkippedPreparation();
          expect(matcher.requests, isEmpty);
          expect(reads, [(original.videoId, original.videoId)]);

          // A lookup authorized before the settings change may still return.
          // It must never dispatch a request for the replacement's bytes.
          matcher.pending = Completer<void>();
          await settings.setMusicUnavailableSongAction(
              MusicUnavailableSongAction.findAnotherVersion);
          await until(() => matcher.requests.isNotEmpty);
          await settings
              .setMusicUnavailableSongAction(MusicUnavailableSongAction.skip);
          matcher.pending!.complete();
          matcher.pending = null;
          await waitForSkippedPreparation();
          expect(reads.map((read) => read.$1), everyElement(original.videoId));
          expect(matcher.requests, hasLength(1));
          matcher.requests.clear();
          reads.clear();
          await settings.setMusicUnavailableSongAction(
              MusicUnavailableSongAction.findAnotherVersion);
        }
        if (retryFirst) {
          await until(() => statuses.value[occurrence]?.canRetry == true);
          matcher.available = true;
          player.retryMusicPreparation(occurrence);
        }
        await alternateRequested.future.timeout(const Duration(seconds: 3));
        expect(matcher.requests, hasLength(retryFirst ? 2 : 1));
        expect(matcher.requests.last.$1.videoId, original.videoId);
        expect(matcher.requests.last.$2, server);
        if (retryFirst) expect(catalog.requests, contains(original.videoId));
        expect(reads, [
          if (retryFirst) (original.videoId, original.videoId),
          (original.videoId, original.videoId),
          (alternate.videoId, alternate.videoId),
        ]);
        expect(statuses.value[occurrence], MusicPreparationStatus.preparing);
        expect(statuses.value.containsKey(alternate.videoId), isFalse);
        expect(player.state.currentQueueId, 'playing');
        expect(player.state.playQueue, [if (!adjacent) 'neighbor', occurrence]);

        alternateBytes.complete('buffered');
        await until(() =>
            statuses.value[occurrence] == MusicPreparationStatus.buffered);
        expect(player.state.videos.last.videoId, original.videoId);
        expect(playbackQueueId(player.state.videos.last), occurrence);
        if (changePolicy) {
          await settings
              .setMusicUnavailableSongAction(MusicUnavailableSongAction.skip);
          await until(() => statuses.value[occurrence]?.canRetry == true);
          expect(matcher.requests, hasLength(1));
          expect(reads.last, (original.videoId, original.videoId));
          expect(player.state.currentQueueId, 'playing');

          // The user can still supply this upload explicitly while Skip is on.
          final chosen = MusicAlternateUpload(alternate).playbackFor(original);
          await player.playVideo(
              [upload('playing'), upload('neighbor'), chosen],
              audio: true);
          reportFirstAudio();
          player.setMusicOpeningPlaybackReady(true);
          await until(() =>
              statuses.value[occurrence] == MusicPreparationStatus.buffered);
          await player.selectQueueOccurrence(occurrence);
          expect(player.state.currentlyPlaying!.playbackSourceId,
              same(chosen.playbackSourceId));
          expect(matcher.requests, hasLength(1));
          return;
        }
        await player.selectQueueOccurrence(occurrence);
        expect(player.state.currentQueueId, occurrence);
        final selected = player.state.currentlyPlaying!;
        expect(selected.videoId, original.videoId);
        final matched = selected.playbackSourceId as MusicAlternateUpload;
        expect(matched.upload.videoId, alternate.videoId);
        expect(matched.confident, isTrue);
      } finally {
        if (matcher.pending case final pending? when !pending.isCompleted) {
          pending.complete();
        }
        if (!alternateBytes.isCompleted) alternateBytes.complete('missing');
        player.setMusicOpeningPlaybackReady(false);
        player.removeAdjacentMusicListener(remember);
        player.awaitMusicStandby = null;
        player.isMusicStandbyBuffered = null;
        musicCatalogService = previousCatalog;
        messenger.setMockMethodCallHandler(channel, null);
      }
    }

    test(
        'a distant unavailable upload buffers its alternate under the original occurrence',
        () => prepareAlternate());
    test('an adjacent unavailable one-rendition song can buffer its alternate',
        () => prepareAlternate(adjacent: true));
    test('distant prefetch preserves untested original renditions for playback',
        () => prepareAlternate(multipleRenditions: true));
    test(
        'adjacent prefetch preserves untested original renditions for playback',
        () => prepareAlternate(adjacent: true, multipleRenditions: true));
    test('prefetch preserves original audio on an approved Companion host',
        () => prepareAlternate(companionRendition: true));
    test('autoplay opens an original with only approved Companion audio',
        () => prepareAlternate(adjacent: true, companionOnly: true));
    test('prefetch leaves an available original backend retry to playback',
        () => prepareAlternate(backendFallback: true));
    test('prefetch leaves an authorized original instance backup to playback',
        () => prepareAlternate(backupInstance: true));
    test(
        'autoplay keeps an empty primary plan with an original backend retry',
        () => prepareAlternate(
            adjacent: true, noRenditions: true, backendFallback: true));
    test(
        'autoplay keeps an empty primary plan with an original instance backup',
        () => prepareAlternate(
            adjacent: true, noRenditions: true, backupInstance: true));
    test(
        'autoplay retries incomplete Music metadata instead of skipping the song',
        () => prepareAlternate(
            adjacent: true, noRenditions: true, incompleteMetadata: true));
    test(
        'retry refreshes the original upload after an unsuccessful alternate search',
        () => prepareAlternate(retryFirst: true));
    test('Skip suppresses alternate preparation and retires old matches',
        () => prepareAlternate(changePolicy: true));

    group('Music transport preferences', () {
      const completed = MediaEvent(state: MediaState.completed);
      const playing = MediaEvent(
        state: MediaState.playing,
        type: MediaEventType.play,
      );
      const paused = MediaEvent(
        state: MediaState.pause,
        type: MediaEventType.pause,
      );

      for (final restartFirst in [false, true]) {
        test(
          'Previous applies the track policy (restart first=$restartFirst)',
          () async {
            if (restartFirst) {
              await settings.setMusicPreviousTrackPolicy(
                MusicPreviousTrackPolicy.restartCurrentAfterThreshold,
              );
            }
            await open(['a', 'b', 'c'], index: 1);
            await player.onProgress(const Duration(seconds: 4));

            await handler.skipToPrevious();
            if (restartFirst) {
              expect(player.state.currentQueueId, 'b');
              expect(player.state.position, Duration.zero);
              expect(player.state.playedVideos, ['a']);
              expect(player.state.playQueue, ['c']);
              player.playPrevious();
            }
            await until(() => player.state.currentQueueId == 'a');
            expect(player.state.playQueue, ['b', 'c']);
          },
        );
      }

      for (final keepPaused in [false, true]) {
        test(
          'manual next respects keep-paused setting ($keepPaused)',
          () async {
            await settings.setMusicKeepPausedOnSkip(keepPaused);
            await open(['a', 'b', 'c']);
            await handler.pause();
            player.setEvent(paused);

            await handler.skipToNext();
            await until(() => player.state.currentQueueId == 'b');
            expect(player.intendsPlayback, !keepPaused);
            expect(player.state.position, Duration.zero);
            if (keepPaused) {
              player.setEvent(const MediaEvent(state: MediaState.ready));
              expect(handler.playbackState.value.playing, isFalse);
            }
          },
        );
      }

      test(
        'Previous and both queue selectors preserve a Music pause',
        () async {
          await settings.setMusicKeepPausedOnSkip(true);
          await open(['a', 'b', 'c'], index: 1);
          player.pause();
          player.setEvent(paused);

          player.playPrevious();
          await until(() => player.state.currentQueueId == 'a');
          expect(player.intendsPlayback, isFalse);
          await player.selectQueueOccurrence('c');
          expect(player.state.currentQueueId, 'c');
          expect(player.intendsPlayback, isFalse);
          await handler.skipToQueueItem(1);
          expect(player.state.currentQueueId, 'b');
          expect(player.intendsPlayback, isFalse);
          player.setEvent(const MediaEvent(state: MediaState.ready));
          expect(handler.playbackState.value.playing, isFalse);
        },
      );

      test(
        'repeat-one cues the same song and waits for explicit Play',
        () async {
          await settings.setRepeatMode(PlayerRepeat.repeatOne);
          await settings.setMusicPauseAtRepeat(true);
          await open(['a', 'b']);
          await player.onProgress(const Duration(seconds: 8));

          player.setEvent(completed);
          await until(
            () =>
                player.state.position == Duration.zero &&
                !player.intendsPlayback,
          );
          expect(player.state.currentQueueId, 'a');
          expect(player.state.playQueue, ['b']);
          expect(handler.playbackState.value.playing, isFalse);

          await handler.play();
          player.setEvent(playing);
          expect(handler.playbackState.value.playing, isTrue);
          expect(player.state.currentQueueId, 'a');
        },
      );

      test(
        'repeat-all advances normally and pauses only at the queue wrap',
        () async {
          await settings.setRepeatMode(PlayerRepeat.repeatAll);
          await settings.setMusicPauseAtRepeat(true);
          await settings.setSongTransitionMode(SongTransitionMode.crossfade);
          await open(['a', 'b']);
          expect(player.automaticMusicSuccessor?.videoId, 'b');

          player.setEvent(completed);
          await until(() => player.state.currentQueueId == 'b');
          expect(player.intendsPlayback, isTrue);
          player.setEvent(playing);
          expect(player.automaticMusicSuccessor, isNull);

          player.setEvent(completed);
          await until(
            () =>
                player.state.currentQueueId == 'a' &&
                player.state.playQueue.isNotEmpty,
          );
          expect(player.state.position, Duration.zero);
          expect(player.state.playedVideos, isEmpty);
          expect(player.state.playQueue, ['b']);
          expect(player.intendsPlayback, isFalse);
          expect(handler.playbackState.value.playing, isFalse);
        },
      );
    });

    test('cold Music selection stays pending through metadata and decoder open',
        () async {
      const target = Video(
          videoId: 'cold',
          musicMetadata: MusicMetadata(title: 'Cold song', artist: 'Band'));
      final occurrence = player.musicQueueSelectionOccurrence(target);
      final metadata = catalog.blocked['cold'] = Completer<void>();
      final selecting = player.selectMusicOccurrence(
          occurrence,
          (current) => player.playVideo([target],
              audio: true, fromMusic: true, songTap: true));
      final pending = player.musicSelectionFeedback.value!;
      expect(pending.occurrence.title, 'Cold song');
      expect(pending.failed, isFalse);
      expect(MusicStartupPriority.active.value, isTrue);
      await until(() => catalog.requests.contains('cold'));
      metadata.complete();
      await selecting;
      expect(player.state.currentQueueId, 'cold');
      expect(player.musicSelectionFeedback.value, same(pending));
      final attempt = player.musicTraceForCurrentSource!;
      player.setEvent(const MediaEvent(state: MediaState.ready));
      expect(player.musicSelectionFeedback.value, isNull);
      expect(attempt.closed, isFalse);
      expect(MusicStartupPriority.active.value, isTrue);
      final generation = player.backendPlaybackGeneration;
      player.confirmMusicStartup(const Video(videoId: 'previous'),
          generation: generation);
      player.confirmMusicStartup(target, generation: generation - 1);
      expect(attempt.closed, isFalse);
      player.confirmMusicStartup(player.state.currentlyPlaying!,
          generation: generation);
      expect(attempt.closed, isTrue);
      await Future<void>.value();
      expect(MusicStartupPriority.active.value, isFalse);
    });

    test('only the mounted cold Music source can admit controls before ready',
        () async {
      (player as _SessionPlayer).engineOwned = true;
      const target = Video(
          videoId: 'cold',
          musicMetadata: MusicMetadata(title: 'Cold song', artist: 'Band'));
      final occurrence = player.musicQueueSelectionOccurrence(target);
      final metadata = catalog.blocked['cold'] = Completer<void>();
      final selecting = player.selectMusicOccurrence(
          occurrence,
          (current) => player
              .playVideo([target], audio: true, fromMusic: true, songTap: true),
          showOpeningPlayer: true);
      await until(() => catalog.requests.contains('cold'));
      final pending = player.musicSelectionFeedback.value!;
      expect(pending.deferPlayerSurface, isTrue);
      player.musicDecoderLoading();
      expect(player.musicSelectionFeedback.value, same(pending));
      metadata.complete();
      await selecting;
      player.musicDecoderLoading();
      final loading = player.musicSelectionFeedback.value!;
      expect(loading.occurrence, occurrence);
      expect(loading.deferPlayerSurface, isFalse);
      expect(loading.showOpeningPlayer, isTrue);
      player.musicDecoderLoading();
      expect(player.musicSelectionFeedback.value, same(loading));
      player.setEvent(const MediaEvent(state: MediaState.ready));
      expect(player.musicSelectionFeedback.value, isNull);
      reportFirstAudio();
    });

    test('Discover tap preempts both audio checks before opening the song',
        () async {
      const origin = (
        surface: MusicCardSurface.discovery,
        collectionId: null,
        entryId: 'disco000001',
      );
      final songs = [
        for (var i = 1; i <= 3; i++)
          MusicTrack(
                  videoId: 'disco00000$i',
                  title: 'Song $i',
                  artists: ['Artist $i'],
                  isListed: true)
              .toVideo()
      ];
      final started = <String>[];
      final cancelled = <String>[];
      final gate = Completer<bool>();
      final policy = MusicRecommendationPlayability.installForTesting(db,
          primary: await db.getCurrentlySelectedServer(),
          preflight: (song, _, current) {
        started.add(song.videoId);
        HttpRequestCancellation.current!
            .onCancel(() => cancelled.add(song.videoId));
        return gate.future;
      });
      var visible = true;
      final verification = policy.filter(songs,
          toVideo: (song) => song, isCurrent: () => visible);
      addTearDown(() {
        visible = false;
        if (!gate.isCompleted) gate.complete(false);
      });
      await until(() => started.length == 2);
      final selected = songs.first;
      final tap = player.selectMusicOccurrence(
          musicCardOccurrence(origin, selected.title!), (current) {
        return player.playMusicResultSong(selected,
            cardOrigin: origin, isCurrent: current);
      });
      expect(cancelled, unorderedEquals(songs.take(2).map((s) => s.videoId)));
      await until(() => catalog.requests.contains(selected.videoId));
      await tap;
      expect(player.state.currentQueueId, selected.videoId);
      expect(gate.isCompleted, isFalse);
      expect(MusicStartupPriority.active.value, isTrue);
      gate.complete(false);
      visible = false;
      reportFirstAudio();
      await verification;
      expect(started, hasLength(2));
      expect(policy.isKnownUnplayable(selected), isFalse);
    });

    for (final onFeedback in [true, false]) {
      final stage = onFeedback ? 'feedback' : 'preemption';
      test('Discover tap superseded during $stage cannot reclaim priority',
          () async {
        const firstId = 'disco000001';
        const secondId = 'disco000002';
        Future<void> tap(String id, Future<void> Function() open) =>
            player.selectMusicOccurrence(
                musicCardOccurrence((
                  surface: MusicCardSurface.discovery,
                  collectionId: null,
                  entryId: id,
                ), id),
                (_) => open());

        final opened = <String>[];
        final hold = Completer<void>();
        final gate = onFeedback
            ? player.musicSelectionFeedback
            : MusicStartupPriority.active;
        late Future<void> replacement;
        late MusicStartupBudget newBudget;
        void replace() {
          gate.removeListener(replace);
          replacement = tap(secondId, () {
            opened.add(secondId);
            newBudget = MusicStartupBudget.current!;
            return hold.future;
          });
        }

        gate.addListener(replace);
        try {
          await tap(firstId, () async {
            opened.add(firstId);
          });
          expect(opened, [secondId]);
          expect(MusicStartupPriority.ownsWindow(player, newBudget), isTrue);
        } finally {
          gate.removeListener(replace);
          hold.complete();
          await replacement;
        }
      });
    }

    test('background verification yields continuously across rapid taps',
        () async {
      final started = Completer<void>();
      final yielded = Completer<void>();
      final oldGate = Completer<void>();
      final replacementGate = Completer<void>();
      var requests = 0;
      final verification = MusicStartupPriority.runBackground(
          checkCurrent: () async {},
          read: () async {
            if (++requests == 2) return 'verified';
            final cancellation = HttpRequestCancellation.current!;
            final aborted = Completer<void>();
            final remove = cancellation.onCancel(aborted.complete);
            started.complete();
            try {
              await aborted.future;
              yielded.complete();
              cancellation.throwIfCancelled();
              throw StateError('The cancelled request continued.');
            } finally {
              remove();
            }
          });
      await started.future;
      final previous = player.selectMusicOccurrence(
          player.musicQueueSelectionOccurrence(const Video(videoId: 'old')),
          (_) => oldGate.future);
      await yielded.future;
      final replacement = player.selectMusicOccurrence(
          player.musicQueueSelectionOccurrence(const Video(videoId: 'new')),
          (_) async {
        // A selected prerequisite, such as finding an artist's first song,
        // can use the same catalog verifier while the background stays paused.
        await MusicStartupPriority.runBackground(
            checkCurrent: () async {},
            read: () async =>
                expect(MusicStartupPriority.active.value, isTrue));
        await replacementGate.future;
      });
      oldGate.complete();
      await previous;
      expect(MusicStartupPriority.active.value, isTrue);
      expect(requests, 1);
      replacementGate.complete();
      await replacement;
      expect(await verification, 'verified');
      expect(requests, 2);
      expect(MusicStartupPriority.active.value, isFalse);
    });

    testWidgets('startup priority expires when playback never confirms',
        (tester) async {
      final owner = Object();
      final request = MusicStartupBudget();
      MusicStartupPriority.begin(owner, request);
      try {
        await tester.pump(const Duration(seconds: 19));
        expect(MusicStartupPriority.active.value, isTrue);
        MusicStartupPriority.begin(owner, request);
        await tester.pump(const Duration(seconds: 1));
        expect(MusicStartupPriority.active.value, isFalse);
      } finally {
        MusicStartupPriority.end(owner, request);
      }
    });

    test('superseded taps close their trace while a late resolver still runs',
        () async {
      final held = Completer<void>();
      late MusicPlaybackTrace old;
      final selecting = player.selectMusicOccurrence(
          player.musicQueueSelectionOccurrence(const Video(videoId: 'old')),
          (_) async {
        old = MusicPlaybackTrace.current!;
        await held.future;
        expect(MusicPlaybackTrace.current, same(old));
        expect(old.closed, isTrue);
      });
      await player.selectMusicOccurrence(
          player.musicQueueSelectionOccurrence(const Video(videoId: 'new')),
          (_) async {
        expect(MusicPlaybackTrace.current, isNot(same(old)));
        expect(old.closed, isTrue);
      });
      held.complete();
      await selecting;
    });

    group('manual Music selection while a song is playing', () {
      late HeldMusicPreparer preparer;

      Video song(String id) => Video(
          videoId: id, musicMetadata: MusicMetadata(title: id, artist: 'Band'));

      setUp(() async {
        await open(['a', 'b', 'c']);
        preparer = HeldMusicPreparer();
        player.manualMusicPreparer = preparer;
      });

      tearDown(() {
        for (final request in preparer.requests.values) {
          if (!request.isCompleted) request.complete(false);
        }
      });

      for (final evicted in [false, true]) {
        test('ordinary tap reuses complete audio (evicted at open: $evicted)',
            () async {
          final platform = debugDefaultTargetPlatformOverride;
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          final api = _ReusedSongService();
          service = api;
          const proxy = MethodChannel('videre/proxy');
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          addTearDown(() {
            messenger.setMockMethodCallHandler(proxy, null);
            debugDefaultTargetPlatformOverride = platform;
          });
          final queries = <String>[];
          messenger.setMockMethodCallHandler(proxy, (call) async {
            if (call.method != 'cachedMusicForPlayback') {
              throw MissingPluginException();
            }
            queries.add(call.arguments['contentId'] as String);
            return {
              'videoId': 'new',
              'title': 'Cached title',
              'artist': 'Band',
              'lengthSeconds': 140,
              'rendition': 'b' * 64
            };
          });
          final selected = song('new').copyWith(isListed: true);
          final switching = player.selectMusicOccurrence(
              player.musicQueueSelectionOccurrence(selected),
              (current) =>
                  player.playMusicResultSong(selected, isCurrent: current));
          await until(() => preparer.requests.containsKey('new'));
          expect(queries, ['new']);
          final candidate = (await preparer.started.future) as Video;
          expect(candidate.playbackSourceId, isA<ReusedMusicAudio>());
          expect(candidate.lengthSeconds, 140);
          expect(candidate.musicMetadata?.title, 'new');
          final plan = await resolveAudioPlaybackSources(
              video: candidate,
              offlineVideo: null,
              sessionId: 'tap',
              isCurrent: () => true);
          expect((plan!.sources.single as ProgressiveAudioSource).uri.scheme,
              'videre-cache');
          expect(CachedMusicPlayback.of(candidate), isNull);
          final opening = preparer.requests['new']!;
          opening.complete(!evicted);
          if (evicted) {
            await until(() => !identical(preparer.requests['new'], opening));
            expect(player.state.currentQueueId, 'a');
            preparer.requests['new']!.complete(true);
          }
          await switching;
          expect(player.state.currentQueueId, 'new');
          expect(api.requests.where((id) => id == 'new'), isEmpty);
          expect(api.refreshed, evicted ? ['new'] : []);
          expect(
              player.state.currentlyPlaying?.playbackSourceId
                  is ReusedMusicAudio,
              !evicted);
        });
      }

      test(
          'tap budget survives silent preparation and only current progress retires it',
          () async {
        final selected = song('new');
        late MusicStartupBudget budget;
        final switchSong = player.selectMusicOccurrence(
            player.musicQueueSelectionOccurrence(selected), (_) {
          budget = MusicStartupBudget.current!;
          return player.playVideo([selected],
              audio: true, fromMusic: true, songTap: true);
        });
        await until(() => preparer.requests.containsKey('new'));
        expect(player.musicStartupBudgetFor(selected), same(budget));
        preparer.requests['new']!.complete(true);
        await switchSong;
        final mounted = player.state.currentlyPlaying!;
        final generation = player.backendPlaybackGeneration;
        expect(player.musicStartupBudgetFor(mounted), same(budget));
        player.confirmMusicStartup(mounted, generation: generation - 1);
        expect(budget.finished, isFalse);
        player.confirmMusicStartup(mounted, generation: generation);
        expect(budget.finished, isTrue);
        expect(player.musicStartupBudgetFor(mounted), isNull);
      });

      test('a tap publishes before metadata and coalesces through decoder open',
          () async {
        final target = player.musicQueueSelectionOccurrence(song('new'));
        final metadata = catalog.blocked['new'] = Completer<void>();
        final original = player.state.currentlyPlaying;
        var starts = 0;
        Future<void> tap() => player.selectMusicOccurrence(target, (current) {
              starts++;
              expect(current(), isTrue);
              expect(player.musicSelectionFeedback.value?.occurrence, target);
              return player.playVideo([song('new')],
                  audio: true, fromMusic: true, songTap: true);
            });

        final first = tap();
        final pending = player.musicSelectionFeedback.value!;
        expect(pending.occurrence, target);
        expect(pending.failed, isFalse);
        final duringMetadata = tap();
        await until(() => catalog.requests.contains('new'));
        expect(player.state.currentlyPlaying, same(original));
        expect(preparer.requests, isEmpty);
        metadata.complete();
        await until(() => preparer.requests.containsKey('new'));
        final duringOpen = tap();
        expect(player.musicSelectionFeedback.value, same(pending));
        expect(starts, 1);
        expect(catalog.requests.where((id) => id == 'new'), hasLength(1));

        // The user's transport intent still belongs to the audible occurrence.
        player.pause();
        expect(player.state.mediaCommand?.type, MediaCommandType.pause);
        expect(player.state.currentlyPlaying, same(original));
        expect(handler.mediaItem.value?.id, 'a');
        preparer.requests['new']!.complete(true);
        await Future.wait([first, duringMetadata, duringOpen]);
        expect(player.state.currentQueueId, 'new');
        expect(player.shouldStartPlayback, isFalse);
        expect(player.musicSelectionFeedback.value, isNull);
      });

      for (final scenario in [
        'verified',
        'unavailable 500',
        'expired',
        'revoked',
        'bare',
        'skip',
        'backend',
        'mixed',
        'denied',
        'cooldown',
      ]) {
        test(
            'original recording recovery after a temporary Music search ($scenario)',
            () async {
          const id = 'original001';
          const backup = Server(id: 'found', url: 'https://found.example');
          const other = Server(id: 'other', url: 'https://other.example');
          final selector = BackendSelector('CHOICE',
              const [BackendOption('0', 'First'), BackendOption('1', 'Second')],
              automaticFallback: true);
          final primary = selector.withSelection(
              const Server(id: 'primary', url: 'https://primary.example'), '0');
          for (final server in [primary, other, backup]) {
            await db.upsertServer(server);
          }
          Future<void> configure(List<Server> backups) =>
              InstanceActivityPreferences.save(
                  db,
                  InstanceActivity.music,
                  InstanceActivityPreference(
                      primaryChoice:
                          InstanceActivityPreferences.choiceId(primary),
                      backups:
                          backups.map(InstanceActivityPreferences.choiceId)));
          await configure([other, backup]);
          await PlaybackInstanceFallback.saveBackendRetries(db, 1);
          if (scenario == 'skip') {
            await settings
                .setMusicUnavailableSongAction(MusicUnavailableSongAction.skip);
          }
          final calls = <String>[];
          var searched = false;
          var now = DateTime.utc(2026, 12, 1);
          final client = MockClient((request) async {
            final origin = request.url.origin;
            final choice = requestCookieValue(request.headers, 'CHOICE');
            const headers = {'content-type': 'application/json'};
            final detail = {
              'type': 'video',
              'videoId': id,
              'title': 'Chosen recording',
              'author': 'Artist - Topic',
              'genre': 'Music',
              'lengthSeconds': 180,
              'isListed': true,
              'adaptiveFormats': [],
              'formatStreams': [],
            };
            if (request.url.path == '/api/v1/search') {
              calls.add('search ${request.url.host}');
              return http.Response(jsonEncode([detail]), 200,
                  headers: headers, request: request);
            }
            if (request.url.path != '/api/v1/videos/$id') {
              return http.Response('[]', 200,
                  headers: headers, request: request);
            }
            calls.add('${request.url.host} ${choice ?? "-"}');
            if (searched &&
                origin == primary.url &&
                scenario == 'mixed' &&
                choice == '0') {
              return http.Response(
                  jsonEncode({
                    'error':
                        'This backend is still starting and not yet available. Please wait for a short time or use another backend.'
                  }),
                  500,
                  headers: headers,
                  request: request);
            }
            if (searched && origin == backup.url && scenario == 'denied') {
              return http.Response('{"error":"Access denied"}', 403,
                  headers: headers, request: request);
            }
            if (searched && origin == backup.url && scenario == 'cooldown') {
              return http.Response('{"error":"Slow down"}', 429,
                  headers: {...headers, 'retry-after': '45'}, request: request);
            }
            if (searched &&
                (origin == primary.url || scenario == 'mixed') &&
                (scenario != 'backend' || choice != '1')) {
              if (scenario == 'unavailable 500') {
                return http.Response(
                    '{"error":"This video is unavailable"}', 500,
                    headers: headers, request: request);
              }
              return http.Response(
                  scenario == 'bare' ? '{}' : '{"error":"Video unavailable"}',
                  404,
                  headers: headers,
                  request: request);
            }
            return http.Response(jsonEncode(detail), 200,
                headers: headers, request: request);
          });
          addTearDown(client.close);
          service =
              Service(httpClient: client, now: () => now, wait: (_) async {});
          final catalog = InvidiousMusicCatalogService(api: service);
          final previousCatalog = musicCatalogService;
          musicCatalogService = catalog;
          addTearDown(() => musicCatalogService = previousCatalog);
          final page = await catalog.searchPageOn(
              'chosen recording', MusicCatalogSearchType.songs, 1, backup,
              verifySongs: true);
          final selection =
              (page.hits.single as MusicCatalogSongHit).track.toVideo();
          searched = true;
          if (scenario == 'expired') now = now.add(const Duration(minutes: 6));
          if (scenario == 'revoked' || scenario == 'backend') {
            await configure([other]);
          }
          final old = player.state.currentlyPlaying;
          final completes = !{'bare', 'skip', 'mixed', 'denied', 'cooldown'}
              .contains(scenario);
          final loading = player.playVideo([selection],
              audio: true, fromMusic: true, songTap: true);
          if (completes) {
            await until(() => preparer.requests.containsKey(id));
            expect(player.state.currentlyPlaying, same(old));
            preparer.requests[id]!.complete(true);
          }
          await loading;
          expect(calls, [
            'search found.example',
            'found.example -',
            'primary.example 0',
            if (scenario == 'mixed') 'primary.example 1',
            if (['verified', 'unavailable 500', 'mixed', 'denied', 'cooldown']
                .contains(scenario))
              'found.example -',
            if (scenario == 'mixed') 'other.example -',
            if (scenario == 'expired' ||
                scenario == 'revoked' ||
                scenario == 'backend')
              'primary.example 1',
            if (scenario == 'expired' || scenario == 'revoked')
              'other.example -',
          ]);
          if (completes) {
            final result = player.state.currentlyPlaying!;
            expect(result.videoId, id);
            expect(result.playbackSourceId, isNot(isA<MusicAlternateUpload>()));
            expect(
                result.playbackConnection?.server.url,
                scenario == 'verified' || scenario == 'unavailable 500'
                    ? backup.url
                    : scenario == 'backend'
                        ? primary.url
                        : other.url);
          } else {
            expect(player.state.currentlyPlaying, same(old));
          }
        });
      }

      for (final (failureKind, eligible, advice) in [
        ('confirmed media refusal', true, false),
        ('generic decoder failure', true, true),
        ('metadata refusal', true, true),
        ('private recording', false, true),
        ('unavailable recording', false, false),
      ]) {
        test(
            'staged Nadeko $failureKind keeps the original queue until admission',
            () async {
          const nadeko = Server(id: 'nadeko', url: 'https://inv.nadeko.net');
          const choice = Server(id: 'manual', url: 'https://manual.example');
          await db.upsertServer(nadeko);
          await db.upsertServer(choice);
          await InstanceActivityPreferences.save(
              db,
              InstanceActivity.music,
              InstanceActivityPreference(
                primaryChoice: InstanceActivityPreferences.choiceId(nadeko),
                backups: [InstanceActivityPreferences.choiceId(choice)],
              ));
          const id = 'refusedsong';
          final destinations = <String>[];
          final client = MockClient((request) async {
            const headers = {'content-type': 'application/json'};
            if (request.url.path != '/api/v1/videos/$id') {
              return http.Response('[]', 200,
                  headers: headers, request: request);
            }
            destinations.add(request.url.origin);
            if (request.url.origin == nadeko.url) {
              if (failureKind == 'metadata refusal') {
                return http.Response('Forbidden', 403, request: request);
              }
            }
            if (failureKind == 'unavailable recording') {
              return http.Response('{"error":"Video unavailable"}', 404,
                  headers: headers, request: request);
            }
            return http.Response(
                jsonEncode(Video(
                  videoId: id,
                  isListed: failureKind != 'private recording',
                  formatStreams: const [],
                  adaptiveFormats: const [],
                ).toJson()),
                200,
                headers: headers,
                request: request);
          });
          addTearDown(client.close);
          service = Service(httpClient: client, wait: (_) async {});

          final target = song(id).copyWith(isListed: true);
          final expectedQueue = [target, song('nextsong001')];
          final occurrence = player.musicQueueSelectionOccurrence(target);
          final original = player.state.currentlyPlaying;
          final selecting = player.selectMusicOccurrence(
              occurrence,
              (_) => player.playVideo(expectedQueue,
                  audio: true, fromMusic: true, songTap: true));
          Completer<bool>? first;
          if (failureKind != 'metadata refusal' &&
              failureKind != 'unavailable recording') {
            await until(() => preparer.requests.containsKey(id));
            first = preparer.requests[id]!;
            // A native refusal includes explicit evidence. Other terminal paths
            // can return without a classified HTTP or decoder error.
            if (failureKind == 'confirmed media refusal') {
              preparer.sourceFailureCallbacks[id]!(ManualMusicSourceFailure(
                  PlayerException(2004, 'Response code: 403', 0,
                      nadekoMediaRefused: true)));
            }
            first.complete(false);
          }
          await selecting;

          final failure = player.musicSelectionFeedback.value!;
          expect(failure.failure?.showsNadekoAdvice, advice);
          expect(
              failure.failure?.reason ==
                  PlaybackFailureReason.nadekoMediaRefused,
              failureKind == 'confirmed media refusal');
          expect(player.musicSelectionInstanceEntry(failure)?.videoId,
              eligible ? id : isNull);
          expect(player.state.currentlyPlaying, same(original));
          final missing = failureKind == 'unavailable recording';
          expect(destinations, [nadeko.url, if (missing) choice.url]);

          final switching = player.selectMusicSelectionInstance(failure, choice,
              expectedGeneration: player.playbackInstanceChoiceGeneration);
          if (!eligible) {
            await switching;
            expect(destinations, [nadeko.url, if (missing) choice.url]);
            return;
          }
          await until(() => !identical(preparer.requests[id], first));
          expect(player.state.currentlyPlaying, same(original));
          expect(destinations, [nadeko.url, choice.url]);
          preparer.requests[id]!.complete(true);
          await switching;
          expect(player.state.currentlyPlaying?.videoId, id);
          expect(player.state.currentlyPlaying?.playbackConnection?.server,
              choice);
          expect(player.state.videos.map((video) => video.videoId),
              expectedQueue.map((video) => video.videoId));
          expect(player.musicSelectionInstanceEntry(failure), isNull);
        });
      }

      for (final staleSuccess in [false, true]) {
        test(
            'duplicate queue occurrences compete independently '
            '(stale success=$staleSuccess)', () async {
          player.manualMusicPreparer = null;
          await open(['a', 'repeat', 'repeat']);
          player.manualMusicPreparer = preparer;
          final firstId = playbackQueueId(player.state.videos[1]);
          final secondId = playbackQueueId(player.state.videos[2]);
          final first = player.selectQueueOccurrence(firstId);
          expect(player.musicSelectionFeedback.value!.occurrence.id, firstId);
          await until(() => preparer.requests.containsKey(firstId));
          final second = player.selectQueueOccurrence(secondId);
          final winner = player.musicSelectionFeedback.value!;
          expect(winner.occurrence.id, secondId);
          await until(() => preparer.requests.containsKey(secondId));
          expect(preparer.current[firstId]!(), isFalse);
          preparer.requests[firstId]!.complete(staleSuccess);
          await first;
          await Future<void>.delayed(Duration.zero);
          expect(player.state.currentQueueId, 'a');
          expect(player.musicSelectionFeedback.value, same(winner));
          preparer.requests[secondId]!.complete(true);
          await second;
          expect(player.state.currentQueueId, secondId);
          expect(player.state.playedVideos, ['a', firstId]);
          expect(player.musicSelectionFeedback.value, isNull);
        });
      }

      test('explicit Retry bypasses prepared Music details', () async {
        final api = _ReusedSongService()..preparedDetails = true;
        service = api;
        final selected = song('new').copyWith(isListed: true);
        final attempt = player.selectMusicOccurrence(
            player.musicQueueSelectionOccurrence(selected),
            (current) =>
                player.playMusicResultSong(selected, isCurrent: current));
        await until(() => preparer.requests.containsKey('new'));
        final first = preparer.requests['new']!;
        first.complete(false);
        await attempt;
        expect(player.musicSelectionFeedback.value!.failed, isTrue);
        final retry =
            player.retryMusicSelection(player.musicSelectionFeedback.value!);
        await until(() => !identical(preparer.requests['new'], first));
        preparer.requests['new']!.complete(true);
        await retry;
        expect(api.offers, [true, false]);
        expect(player.state.currentQueueId, 'new');
      });

      for (final stale in [false, true]) {
        test(
            'manual opening refreshes the same song after ${stale ? "stale details" : "a stall"}',
            () async {
          final api = _ReusedSongService()..preparedDetails = stale;
          service = api;
          final selected = song('new').copyWith(isListed: true);
          final before = player.state.currentlyPlaying;
          final attempt = player.selectMusicOccurrence(
              player.musicQueueSelectionOccurrence(selected),
              (current) =>
                  player.playMusicResultSong(selected, isCurrent: current));
          await until(() => preparer.requests.containsKey('new'));
          final first = preparer.requests['new']!;
          final candidate = await preparer.started.future as Video;
          expect(candidate.playbackSourceId is PreparedMusicSource, stale);
          first.completeError(ManualMusicSourceFailure(
              PlayerException(0, null, null,
                  uploadUnavailable: stale, backendRetryable: !stale),
              refreshStalledOpening: !stale));
          await until(() => !identical(preparer.requests['new'], first));
          expect(player.state.currentlyPlaying, same(before));
          expect(player.state.isPlaying, isTrue);
          expect(api.refreshed, ['new']);
          preparer.requests['new']!.complete(true);
          await attempt;
          expect(player.state.currentQueueId, 'new');
          expect(player.state.currentlyPlaying!.playbackSourceId,
              isNot(same(candidate.playbackSourceId)));
        });
      }

      test('failed tap on a paused queue has a single scoped Retry', () async {
        player.pause();
        player.setEvent(const MediaEvent(
            state: MediaState.pause, type: MediaEventType.pause));
        final original = player.state;
        final selection = player.selectQueueOccurrence('b');
        await until(() => preparer.requests.containsKey('b'));
        final attempt = preparer.requests['b']!;
        attempt.complete(false);
        await selection;
        final failed = player.musicSelectionFeedback.value!;
        expect(failed.failed, isTrue);
        expect(failed.occurrence.id, 'b');
        expect(player.state.currentlyPlaying, same(original.currentlyPlaying));
        expect(player.state.playQueue, original.playQueue);
        expect(player.state.mediaCommand, same(original.mediaCommand));
        expect(player.state.isPlaying, isFalse);

        final retry = player.retryMusicSelection(failed);
        final pending = player.musicSelectionFeedback.value!;
        expect(pending.occurrence, failed.occurrence);
        expect(pending.failed, isFalse);
        await until(() => !identical(preparer.requests['b'], attempt));
        final retryDecoder = preparer.requests['b']!;
        final newer = player.selectQueueOccurrence('c');
        await until(() => preparer.requests.containsKey('c'));
        final winner = player.musicSelectionFeedback.value;
        await player.retryMusicSelection(failed);
        expect(player.musicSelectionFeedback.value, same(winner));
        retryDecoder.complete(true);
        await retry;
        await Future<void>.delayed(Duration.zero);
        expect(player.state.currentQueueId, 'a');
        preparer.requests['c']!.complete(true);
        await newer;
        expect(player.state.currentQueueId, 'c');
        expect(player.musicSelectionFeedback.value, isNull);
      });

      for (final profileSwitch in [false, true]) {
        test(
            'navigation retires feedback before preparation finishes '
            '(profile switch=$profileSwitch)', () async {
          final selection = player.selectQueueOccurrence('b');
          await until(() => preparer.requests.containsKey('b'));
          if (profileSwitch) {
            await player.prepareForProfileSwitch();
          } else {
            expect(player.handleBackButton(false, RouteInfo()), isTrue);
          }
          expect(player.musicSelectionFeedback.value, isNull);
          expect(preparer.current['b']!(), !profileSwitch);
          preparer.requests['b']!.complete(true);
          await selection;
          await Future<void>.delayed(Duration.zero);
          expect(player.musicSelectionFeedback.value, isNull);
          expect(player.state.currentQueueId, profileSwitch ? null : 'b');
        });
      }

      test('explicit cancellation still retires a minimized request', () async {
        final selection = player.selectQueueOccurrence('b');
        await until(() => preparer.requests.containsKey('b'));
        player.dismissMusicOpeningPlayer();
        expect(preparer.current['b']!(), isTrue);
        player.cancelPendingMusicSelection();
        expect(preparer.current['b']!(), isFalse);
        preparer.requests['b']!.complete(true);
        await selection;
        expect(player.state.currentQueueId, 'a');
      });

      test('Back before a song resolves keeps its tap and suppresses expansion',
          () async {
        final route = Completer<void>();
        final resumed = Completer<void>();
        final selection = player.selectMusicOccurrence(
            player.musicQueueSelectionOccurrence(song('new')), (current) async {
          await route.future;
          if (current()) {
            await player.playVideo([song('new')],
                audio: true, fromMusic: true, songTap: true);
          }
          resumed.complete();
        });
        expect(player.musicSelectionFeedback.value!.occurrence.id, 'new');
        expect(player.handleBackButton(false, RouteInfo()), isTrue);
        expect(player.musicSelectionFeedback.value, isNull);
        route.complete();
        await until(() => preparer.requests.containsKey('new'));
        preparer.requests['new']!.complete(true);
        await Future.wait([selection, resumed.future]);
        expect(player.state.currentQueueId, 'new');
        expect(catalog.requests, contains('new'));
        expect(player.state.isMini, isTrue);
      });

      for (final (shuffle, startIndex) in [(false, 0), (false, 2), (true, 0)]) {
        test(
            'collection queue preserves copies at index $startIndex '
            '(shuffle=$shuffle)', () async {
          player.manualMusicPreparer = null;
          await settings.setShuffle(true);
          final firstSource = PlaylistReference(
            kind: PlaylistSourceKind.local,
            playlistId: 'local:first-source',
            profileId: db.profileId,
          );
          final secondSource = PlaylistReference(
            kind: PlaylistSourceKind.local,
            playlistId: 'local:second-source',
            profileId: db.profileId,
          );
          final tracks = [song('a'), song('b'), song('a'), song('c')];
          final originalIds =
              assignPlaybackQueueIds(tracks).map(playbackQueueId).toList();
          final expectedSources = {
            originalIds.first: musicPlaylistRecommendationKey(firstSource),
            originalIds[2]: musicPlaylistRecommendationKey(secondSource),
          };

          await player.playMusicCollectionQueue(
            [
              tracks.first,
              song('filtered').copyWith(filtered: true),
              ...tracks.skip(1),
            ],
            queueTitle: 'Selected collections',
            shuffle: shuffle,
            startIndex: shuffle || startIndex == 0 ? null : startIndex + 1,
            recommendationSources: [
              firstSource,
              secondSource,
              null,
              secondSource,
              null,
            ],
          );

          final ordered = player.state.videos;
          final ids = ordered.map(playbackQueueId).toList();
          if (shuffle) {
            expect(ordered.map((track) => track.videoId),
                unorderedEquals(['a', 'b', 'a', 'c']));
          } else {
            expect(ordered.map((track) => track.videoId), ['a', 'b', 'a', 'c']);
          }
          expect(ids.toSet(), hasLength(tracks.length));
          expect(player.state.currentQueueId, ids[startIndex]);
          expect(player.state.playedVideos, ids.take(startIndex).toList());
          expect(player.state.playQueue, ids.skip(startIndex + 1).toList());
          expect(
              player
                  .captureMusicPlaybackCheckpoint()
                  ?.musicRecommendationSources,
              expectedSources);

          expect(
              await player.enqueueMusicCollectionQueue([song('a'), song('a')],
                  recommendationSources: [secondSource, firstSource]),
              isTrue);
          final appended = player.state.videos
              .skip(ids.length)
              .map(playbackQueueId)
              .toList();
          expect(appended.toSet(), hasLength(2));
          expect(appended.toSet().intersection(ids.toSet()), isEmpty);
          expect(player.state.currentQueueId, ids[startIndex]);
          expect(player.state.playQueue,
              [...ids.skip(startIndex + 1), ...appended]);
          expect(
              player
                  .captureMusicPlaybackCheckpoint()
                  ?.musicRecommendationSources,
              {
                ...expectedSources,
                appended.first: musicPlaylistRecommendationKey(secondSource),
                appended.last: musicPlaylistRecommendationKey(firstSource),
              });
        });
      }

      test('a cancelled collection selection cannot replace active playback',
          () async {
        final before = player.state;
        final generation = player.playlistGeneration;
        var current = true;
        final switching = player.playMusicCollectionQueue([song('new')],
            queueTitle: 'Selected collections', isCurrent: () => current);
        await until(() => preparer.requests.containsKey('new'));

        current = false;
        preparer.requests['new']!.complete(true);
        await switching;

        expect(player.playlistGeneration, generation);
        expect(player.state.currentQueueId, before.currentQueueId);
        expect(player.state.playQueue, before.playQueue);
      });

      for (final succeeds in [true, false]) {
        test(
            'the media session stays active when the queue ends while a song '
            'is being selected (succeeds=$succeeds)', () async {
          player.manualMusicPreparer = null;
          await open(['last']);
          await settings.setRepeatMode(PlayerRepeat.noRepeat);
          player.manualMusicPreparer = preparer;
          final switching = player.playVideo([song('new')], audio: true);
          await until(() => preparer.requests.containsKey('new'));
          player.setEvent(const MediaEvent(state: MediaState.completed));
          expect(handler.playbackState.value.playing, isTrue);
          expect(handler.playbackState.value.processingState,
              AudioProcessingState.buffering);
          preparer.requests['new']!.complete(succeeds);
          await switching;
          if (succeeds) {
            player.setEvent(const MediaEvent(state: MediaState.ready));
            expect(handler.playbackState.value.playing, isTrue);
            player.setEvent(const MediaEvent(
                state: MediaState.playing, type: MediaEventType.play));
            expect(handler.playbackState.value.processingState,
                AudioProcessingState.ready);
          } else {
            expect(handler.playbackState.value.playing, isFalse);
            expect(handler.playbackState.value.processingState,
                AudioProcessingState.completed);
          }
        });
      }

      test(
          'a manual replacement takes over an automatic gap without releasing '
          'the Android session', () async {
        await settings.setSongTransitionMode(SongTransitionMode.pause);
        await settings.setSongTransitionSeconds(10);
        final switching = player.playVideo([song('new')], audio: true);
        await until(() => preparer.requests.containsKey('new'));
        player.setEvent(const MediaEvent(state: MediaState.completed));
        expect(handler.playbackState.value.playing, isTrue);
        preparer.requests['new']!.complete(true);
        await switching;
        player.setEvent(const MediaEvent(state: MediaState.ready));
        expect(handler.playbackState.value.playing, isTrue);
        expect(handler.playbackState.value.processingState,
            AudioProcessingState.buffering);
        player.setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.play));
        expect(handler.playbackState.value.processingState,
            AudioProcessingState.ready);
      });

      for (final interrupt in [true, false]) {
        test(
            'pausing after EOF releases the service while a selection is held '
            '(audio focus=$interrupt)', () async {
          player.manualMusicPreparer = null;
          await open(['last']);
          await settings.setRepeatMode(PlayerRepeat.noRepeat);
          player.manualMusicPreparer = preparer;
          final switching = player.playVideo([song('new')], audio: true);
          await until(() => preparer.requests.containsKey('new'));
          player.setEvent(const MediaEvent(state: MediaState.completed));
          expect(handler.playbackState.value.playing, isTrue);
          if (interrupt) {
            player.handleAudioInterruption(
                AudioInterruptionEvent(true, AudioInterruptionType.unknown));
          } else {
            await handler.pause();
          }
          expect(handler.playbackState.value.playing, isFalse);
          preparer.requests['new']!.complete(true);
          await switching;
          player.setEvent(const MediaEvent(state: MediaState.ready));
          expect(player.shouldStartPlayback, isFalse);
          expect(handler.playbackState.value.playing, isFalse);
        });
      }

      test(
          'Back keeps the current duplicate playing until its selection is ready',
          () async {
        player.manualMusicPreparer = null;
        await open(['a', 'b', 'a'], index: 2);
        player.manualMusicPreparer = preparer;
        final before = player.state;
        final occurrence = before.currentQueueId;
        expect(occurrence, isNot(playbackQueueId(before.videos.first)));
        expect(before.isMini, isFalse);
        expect(handler.mediaItem.value?.id, 'a');
        final selection = player.playVideo([song('new')], audio: true);
        await until(() => preparer.requests.containsKey('new'));

        expect(player.handleBackButton(false, RouteInfo()), isTrue);
        expect(player.state.isMini, isTrue);
        expect(player.state.currentQueueId, occurrence);
        expect(player.state.playQueue, before.playQueue);
        expect(player.state.mediaCommand, same(before.mediaCommand));
        preparer.requests['new']!.complete(true);
        await selection;

        expect(player.state.currentQueueId, 'new');
        expect(player.state.isMini, isTrue);
        expect(player.state.playedVideos, isEmpty);
        expect(player.state.playQueue, isEmpty);
        expect(handler.mediaItem.value?.id, 'new');
        expect(handler.playbackState.value.playing, isTrue);
      });

      for (final pause in [false, true]) {
        test('Play all handles an unavailable staged opener (pause=$pause)',
            () async {
          await settings
              .setMusicUnavailableSongAction(MusicUnavailableSongAction.skip);
          final metadata = catalog.blocked['missing'] = Completer<void>();
          catalog.failures['missing'] = InvidiousServiceError(
              'Video unavailable',
              statusCode: 404,
              errorCode: 'Video unavailable');
          final selecting = player.playVideo([song('missing'), song('next')],
              audio: true, fromMusic: true);
          await until(() => catalog.requests.contains('missing'));
          expect(player.state.currentQueueId, 'a');
          if (pause) player.pause();
          metadata.complete();
          await selecting;
          if (pause) {
            expect(player.state.currentQueueId, 'a');
            expect(player.intendsPlayback, isFalse);
            expect(catalog.requests, isNot(contains('next')));
          } else {
            await until(() => player.state.currentQueueId == 'next');
            expect(player.state.playedVideos, ['missing']);
            expect(player.isMusicQueueOccurrenceUnavailable('missing'), isTrue);
            expect(
                catalog.requests.where((id) => id == 'missing'), hasLength(1));
          }
        });
      }

      test('a failed candidate leaves the running queue and controls intact',
          () async {
        const position = Duration(seconds: 17);
        player.setEvent(const MediaEvent(
            state: MediaState.playing,
            type: MediaEventType.progress,
            value: position));
        final mounted = player.state.currentlyPlaying;
        final command = player.state.mediaCommand;
        final generation = player.backendPlaybackGeneration;
        final failure = player.musicSelectionFailureRevision.value;
        final selecting = player.playVideo([song('x'), song('y')], audio: true);
        await until(() => preparer.requests.containsKey('x'));
        void expectOldQueue() {
          expect(player.state.currentlyPlaying, same(mounted));
          expect(player.backendPlaybackGeneration, generation);
          expect(player.state.mediaCommand, same(command));
          expect(player.state.videos.map(playbackQueueId), ['a', 'b', 'c']);
          expect(player.state.playedVideos, isEmpty);
          expect(player.state.playQueue, ['b', 'c']);
          expect(player.state.isPlaying, isTrue);
          expect(player.state.position, position);
          expect(handler.mediaItem.value?.id, 'a');
          expect(handler.playbackState.value.playing, isTrue);
        }

        expectOldQueue();
        preparer.requests['x']!.complete(false);
        await selecting;
        expectOldQueue();
        expect(player.state.mediaEvent.state, isNot(MediaState.error));
        expect(player.musicSelectionFailureRevision.value, failure + 1);
      });

      test('a backup requires a public song and a retryable selection failure',
          () async {
        final original = player.state.currentlyPlaying;
        for (final (id, listed, retryable, offersBackup) in [
          ('retryable01', true, true, true),
          ('terminal001', true, false, false),
          ('unknown0001', null, true, false),
        ]) {
          final selecting = player
              .playVideo([song(id).copyWith(isListed: listed)], audio: true);
          await until(() => preparer.requests.containsKey(id));
          preparer.requests[id]!.completeError(ManualMusicSourceFailure(
              'stream open failed',
              canTryInstanceFallback: retryable));
          await selecting;
          expect(player.canConfigureMusicSelectionBackup, offersBackup);
          expect(player.state.currentlyPlaying, same(original));
        }
      });

      for (final (scenario, automatic, status, ready) in [
        ('same instance', true, 200, true),
        ('native 404', true, 200, true),
        ('native 410 with fallback disabled', false, 200, false),
        ('native 404 and missing backup', true, 200, false),
        ('native 404 and unexplained backup', true, 200, false),
        ('disabled', false, 200, false),
        ('exhausted audio', true, 200, false),
        ('incomplete metadata', true, 200, false),
        ('incomplete without alternatives', false, 200, false),
        ('incomplete then refused', true, 403, false),
        ('incomplete then cooldown', true, 429, false),
        ('exhausted metadata', true, 503, false),
        ('cooldown', true, 429, false),
      ]) {
        test('a Music tap handles missing audio ($scenario)', () async {
          final previousCatalog = musicCatalogService;
          final catalog = _MatchedUploadCatalog(song('alternate01'))
            ..available = false;
          musicCatalogService = catalog;
          addTearDown(() => musicCatalogService = previousCatalog);
          final selector = BackendSelector(
              'ROUTE',
              const [
                BackendOption('0', 'First'),
                BackendOption('1', 'Second'),
                BackendOption('2', 'Third'),
              ],
              automaticFallback: automatic);
          final primary = selector.withSelection(
              const Server(id: 'music-primary', url: 'https://music.example'),
              '0');
          const backup =
              Server(id: 'music-backup', url: 'https://backup.example');
          final backupMissing = scenario == 'native 404 and missing backup';
          final backupUnexplained =
              scenario == 'native 404 and unexplained backup';
          final incomplete = scenario.startsWith('incomplete');
          final useBackup = backupMissing || backupUnexplained;
          await db.upsertServer(primary);
          if (useBackup) await db.upsertServer(backup);
          await PlaybackInstanceFallback.saveBackendRetries(db, 1);
          await InstanceActivityPreferences.save(
              db,
              InstanceActivity.music,
              InstanceActivityPreference(
                  primaryChoice: InstanceActivityPreferences.choiceId(primary),
                  backups: [
                    if (useBackup) InstanceActivityPreferences.choiceId(backup)
                  ]));
          const id = 'emptysong01';
          final requests = <String?>[];
          final client = MockClient((request) async {
            const json = {'content-type': 'application/json'};
            if (request.url.path != '/api/v1/videos/$id') {
              return http.Response('[]', 200, headers: json, request: request);
            }
            final origin = request.url.origin;
            expect(origin, anyOf(primary.url, backup.url));
            final choice = requestCookieValue(request.headers, 'ROUTE');
            requests.add(choice);
            if (origin == backup.url) {
              return http.Response(
                  backupMissing ? '{"error":"Video unavailable"}' : '{}',
                  backupMissing ? 410 : 404,
                  headers: json,
                  request: request);
            }
            if (choice == '1' && useBackup) {
              return http.Response('{"error":"Video unavailable"}', 404,
                  headers: json, request: request);
            }
            if (choice == '1' && status != 200) {
              return http.Response('{"error":"Metadata unavailable"}', status,
                  headers: {
                    ...json,
                    if (status == 429) 'retry-after': '30',
                  },
                  request: request);
            }
            final partial = incomplete && choice == '0';
            return http.Response(
                jsonEncode(Video(
                    videoId: id,
                    isListed: true,
                    lengthSeconds: partial ? 0 : null,
                    dashUrl:
                        partial ? '$origin/api/manifest/dash/id/$id' : null,
                    adaptiveFormats: const [],
                    formatStreams: const []).toJson()),
                200,
                headers: json,
                request: request);
          });
          addTearDown(client.close);
          service = Service(httpClient: client, wait: (_) async {});

          final old = player.state.currentlyPlaying;
          var finished = false;
          final target = song(id).copyWith(isListed: true);
          final selecting = player
              .selectMusicOccurrence(
                  player.musicQueueSelectionOccurrence(target),
                  (_) => player.playVideo([target],
                      audio: true, fromMusic: true, songTap: true))
              .whenComplete(() => finished = true);
          await until(() => preparer.requests.containsKey(id));
          final first = preparer.requests[id]!;
          final missing = ManualMusicSourceFailure(switch (scenario) {
            'native 404' ||
            'native 404 and missing backup' ||
            'native 404 and unexplained backup' =>
              PlayerException(2004, 'Response code: 404', 0,
                  uploadUnavailable: true),
            'native 410 with fallback disabled' => PlayerException(
                2004, 'Response code: 410', 0,
                uploadUnavailable: true),
            _ => const NoPlayableMusicRendition(),
          });
          first.completeError(missing);
          await until(
              () => finished || !identical(preparer.requests[id], first));
          expect(player.state.currentlyPlaying, same(old));
          final retry = preparer.requests[id]!;
          if (retry != first) {
            expect(automatic && status == 200, isTrue);
            expect(catalog.requests, isEmpty);
            if (ready) {
              retry.complete(true);
            } else {
              retry.completeError(missing);
            }
          }
          await selecting;

          expect(requests, [
            '0',
            if (automatic) '1',
            if (status == 503) '1',
            if (useBackup) null,
          ]);
          final searchAlternate =
              !ready && status == 200 && !backupUnexplained && !incomplete;
          expect(catalog.requests, hasLength(searchAlternate ? 1 : 0));
          if (catalog.requests case [(final original, final expected)]) {
            expect(original.videoId, id);
            expect(original.musicMetadata?.artist, 'Band');
            expect(expected?.accountId, primary.accountId);
          }
          if (ready) {
            final committed = player.state.currentlyPlaying;
            expect(committed?.videoId, id);
            expect(committed?.musicMetadata?.artist, 'Band');
            expect(committed?.backendPlayback?.label, 'Second');
          } else {
            expect(player.state.currentlyPlaying, same(old));
            final failure = player.musicSelectionFeedback.value?.failure;
            expect(failure?.webPlayerVideoId,
                incomplete && !automatic ? id : isNull);
            if (incomplete && status != 200) {
              expect(failure?.instance?.accountId, primary.accountId);
              expect(
                  failure?.error,
                  isA<InvidiousServiceError>()
                      .having((e) => e.statusCode, 'status', status));
            }
          }
          expect(
              selector.selectedValue(db.getAccount(primary.accountId)!), '0');
        });
      }

      for (final (
            status,
            expectBackup,
            missingRendition,
            primaryEmpty,
            allEmpty
          ) in [
        (500, true, false, false, false),
        (429, false, false, false, false),
        (500, true, true, false, false),
        (500, true, true, true, false),
        (500, true, true, true, true),
      ]) {
        test(
            'staged Music handles backend metadata $status after a stream error '
            '(backup missing audio=$missingRendition, '
            'primary missing audio=$primaryEmpty, all missing audio=$allEmpty)',
            () async {
          final previousCatalog = musicCatalogService;
          final catalog = _MatchedUploadCatalog(song('alternate01'))
            ..available = false;
          musicCatalogService = catalog;
          addTearDown(() => musicCatalogService = previousCatalog);
          final selector = BackendSelector('ROUTE', const [
            BackendOption('initial', 'Initial'),
            BackendOption('second', 'Second'),
          ]);
          final primary = selector.withSelection(
              const Server(
                  id: 'staged-primary', url: 'https://primary.example'),
              'initial');
          const backup =
              Server(id: 'staged-backup', url: 'https://backup.example');
          const next = Server(id: 'staged-next', url: 'https://next.example');
          await db.upsertServer(primary);
          await db.upsertServer(backup);
          await db.upsertServer(next);
          await InstanceActivityPreferences.save(
              db,
              InstanceActivity.music,
              InstanceActivityPreference(
                  primaryChoice: InstanceActivityPreferences.choiceId(primary),
                  backups: [
                    InstanceActivityPreferences.choiceId(backup),
                    InstanceActivityPreferences.choiceId(next),
                  ]));

          const id = 'stagedsong1';
          final destinations = <String>[];
          final client = MockClient((request) async {
            const headers = {'content-type': 'application/json'};
            if (request.url.path != '/api/v1/videos/$id') {
              return http.Response('[]', 200,
                  headers: headers, request: request);
            }
            final origin = request.url.origin;
            destinations.add(origin);
            if (origin == primary.url &&
                request.headers['cookie']?.contains('ROUTE=second') == true) {
              return http.Response(
                  '{"error":"Metadata request failed"}', status,
                  headers: headers, request: request);
            }
            return http.Response(
                jsonEncode(Video(
                  videoId: id,
                  isListed: true,
                  formatStreams: const [],
                  adaptiveFormats: const [],
                ).toJson()),
                200,
                headers: headers,
                request: request);
          });
          addTearDown(client.close);
          service = Service(httpClient: client, wait: (_) async {});

          final original = player.state.currentlyPlaying;
          var finished = false;
          final selecting = player.playVideo(
              [song(id).copyWith(isListed: true)],
              audio: true,
              fromMusic: true,
              songTap: true).whenComplete(() => finished = true);
          await until(() => preparer.requests.containsKey(id));
          final first = preparer.requests[id]!;
          first.completeError(primaryEmpty
              ? const ManualMusicSourceFailure(NoPlayableMusicRendition())
              : const ManualMusicSourceFailure('stream open failed',
                  canTryInstanceFallback: true));
          await until(
              () => finished || !identical(preparer.requests[id], first));
          expect(player.state.currentlyPlaying, same(original));
          if (preparer.requests[id] case final retry? when retry != first) {
            if (missingRendition) {
              retry.completeError(
                  const ManualMusicSourceFailure(NoPlayableMusicRendition()));
              await until(
                  () => finished || !identical(preparer.requests[id], retry));
              expect(player.state.currentlyPlaying, same(original));
              if (preparer.requests[id] case final last? when last != retry) {
                if (allEmpty) {
                  last.completeError(const ManualMusicSourceFailure(
                      NoPlayableMusicRendition()));
                } else {
                  last.complete(true);
                }
              }
            } else {
              retry.complete(true);
            }
          }
          await selecting;

          expect(destinations.first, primary.url);
          expect(destinations.where((origin) => origin == primary.url),
              hasLength(greaterThan(1)));
          expect(destinations.where((origin) => origin == backup.url),
              expectBackup ? [backup.url] : isEmpty);
          expect(destinations.where((origin) => origin == next.url),
              missingRendition ? [next.url] : isEmpty);
          expect(catalog.requests, isEmpty);
          if (expectBackup && !allEmpty) {
            expect(player.state.currentlyPlaying?.playbackConnection?.server,
                missingRendition ? next : backup);
          } else {
            expect(player.state.currentlyPlaying, same(original));
          }
        });
      }

      test('a song tap resets shuffle only after its selection commits',
          () async {
        await settings.setShuffle(true);
        player.generatePlayQueue();
        final current = player.state.currentQueueId;
        final upcoming = player.state.playQueue.toList();
        expect(settings.state.musicRetainShuffleOnSongTap, isTrue);
        await settings.setMusicRetainShuffleOnSongTap(false);
        expect(settings.state.playerShuffleMode, isTrue);
        expect(player.state.playQueue, upcoming);

        final failed = player.playVideo([song('failed')],
            audio: true, fromMusic: true, songTap: true);
        await until(() => preparer.requests.containsKey('failed'));
        expect(settings.state.playerShuffleMode, isTrue);
        preparer.requests['failed']!.complete(false);
        await failed;
        expect(settings.state.playerShuffleMode, isTrue);
        expect(player.state.currentQueueId, current);
        expect(player.state.playQueue, upcoming);

        final replacement = [song('x'), song('y'), song('z')];
        final explicit = player.playVideo(replacement,
            audio: true, fromMusic: true, startIndex: 1);
        await until(() => preparer.requests.containsKey('y'));
        preparer.requests['y']!.complete(true);
        await explicit;
        expect(settings.state.playerShuffleMode, isTrue);
        expect(player.state.currentQueueId, 'y');
        expect(player.state.playedVideos, isEmpty);
        expect(player.state.playQueue, unorderedEquals(['x', 'z']));

        player.setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.play));
        final tapped = player.playVideo([song('d'), song('e'), song('f')],
            audio: true, fromMusic: true, startIndex: 1, songTap: true);
        await until(() => preparer.requests.containsKey('e'));
        expect(settings.state.playerShuffleMode, isTrue);
        preparer.requests['e']!.complete(true);
        await tapped;
        expect(settings.state.playerShuffleMode, isFalse);
        expect(player.state.currentQueueId, 'e');
        expect(player.state.playedVideos, ['d']);
        expect(player.state.playQueue, ['f']);
      });

      test('two queue-row taps publish only the last admitted occurrence',
          () async {
        final failure = player.musicSelectionFailureRevision.value;
        final first = player.selectQueueOccurrence('b');
        await until(() => preparer.requests.containsKey('b'));
        final second = player.selectQueueOccurrence('c');
        await until(() => preparer.requests.containsKey('c'));
        expect(preparer.current['b']!(), isFalse);
        expect(preparer.current['c']!(), isTrue);
        preparer.requests['b']!.complete(true);
        await first;
        expect(player.state.currentQueueId, 'a');
        expect(player.state.playedVideos, isEmpty);
        expect(player.state.playQueue, ['b', 'c']);
        preparer.requests['c']!.complete(true);
        await second;
        expect(player.state.currentQueueId, 'c');
        expect(player.state.playedVideos, ['a', 'b']);
        expect(player.state.playQueue, isEmpty);
        expect(player.musicSelectionFailureRevision.value, failure);
      });

      test(
          'a retryable song selection commits only the ready alternate backend',
          () async {
        final selector = BackendSelector('ROUTE',
            const [BackendOption('0', 'First'), BackendOption('1', 'Second')],
            automaticFallback: true);
        final preferred =
            selector.withSelection(await db.getCurrentlySelectedServer(), '0');
        await db.upsertServer(preferred);
        final requests = <String?>[];
        final client = MockClient((request) async {
          expect(request.url.path, '/api/v1/videos/x');
          requests.add(requestCookieValue(request.headers, 'ROUTE'));
          return http.Response(
              '{"videoId":"x","title":"Upload","adaptiveFormats":[],"formatStreams":[],"captions":[]}',
              200,
              headers: {'content-type': 'application/json'});
        });
        addTearDown(client.close);
        service = Service(httpClient: client);
        final firstRoute = BackendPlayback(preferred);
        final selected = song('x').copyWith(
            backendPlayback: firstRoute,
            playbackConnection: firstRoute,
            adaptiveFormats: const [],
            formatStreams: const []);
        final original = player.state.currentlyPlaying;
        final command = player.state.mediaCommand;
        final failure = player.musicSelectionFailureRevision.value;
        final selecting = player.playVideo([selected], audio: true);
        await preparer.started.future;
        final first = preparer.requests['x']!;
        first.completeError(const ManualMusicSourceFailure('transport'));
        await until(() => !identical(preparer.requests['x'], first));
        expect(requests, ['1']);
        expect(player.state.currentlyPlaying, same(original));
        expect(player.state.mediaCommand, same(command));
        expect(player.state.playQueue, ['b', 'c']);
        expect(player.state.isPlaying, isTrue);
        expect(handler.mediaItem.value?.id, 'a');

        preparer.requests['x']!.complete(true);
        await selecting;
        final committed = player.state.currentlyPlaying!;
        expect(committed.videoId, 'x');
        expect(committed.backendPlayback?.label, 'Second');
        expect(committed.musicMetadata?.artist, 'Band');
        expect(player.state.requestedBackend, same(committed.backendPlayback));
        expect(handler.mediaItem.value?.id, 'x');
        expect(player.musicSelectionFailureRevision.value, failure);
        expect(
            selector.selectedValue(await db.getCurrentlySelectedServer()), '0');
      });

      test('a failed opportunistic download tries the current online route',
          () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await db.saveSetting(SettingsValue(
            SponsorSegmentType.musicOffTopic.settingsName(), 'false'));
        final selected = song('x');
        final server = await db.getCurrentlySelectedServer();
        final digest = 'a' * 64;
        final provenance = DownloadPlaybackProvenance.tryFromJson({
          'version': 1,
          'profileId': server.profileId,
          'accountId': server.accountId,
          'origin': Uri.parse(server.url).origin,
          'contentId': selected.videoId,
          'audioOnly': true,
          'container': 'webm',
          'audio': {
            'itag': '251',
            'clen': '4096',
            'lmt': '1',
            'typeSha256': digest,
            'audioTrackSha256': null,
            'trackDimensionsSha256': digest,
          },
          'videoHeight': null,
          'defaultAudioTrack': true,
          'byteLength': 4096,
          'sha256': digest,
        })!;
        await db.upsertDownload(DownloadedVideo(
            videoId: selected.videoId,
            title: selected.musicMetadata!.title,
            musicMetadata: selected.musicMetadata,
            profileId: server.profileId,
            accountId: server.accountId,
            audioOnly: true,
            folderUri: 'content://files/tree/music',
            storageUri: 'content://files/document/track',
            container: DownloadContainer.webm,
            downloadComplete: true,
            playbackProvenance: provenance,
            lengthSeconds: 120,
            quality: 'audio'));
        final started = Completer<void>();
        final response = Completer<void>();
        final requests = <Uri>[];
        final client = MockClient((request) async {
          requests.add(request.url);
          if (!started.isCompleted) started.complete();
          await response.future;
          return http.Response(
              '{"videoId":"x","title":"Upload","adaptiveFormats":[],"formatStreams":[],"captions":[]}',
              200,
              headers: {'content-type': 'application/json'});
        });
        // Keep adjacent queue preparation out of the selected song's HTTP mock.
        player.removeAdjacentMusicListener(remember);
        addTearDown(client.close);
        addTearDown(() {
          if (!response.isCompleted) response.complete();
        });
        service = Service(httpClient: client);
        final original = player.state.currentlyPlaying;
        final command = player.state.mediaCommand;
        final failure = player.musicSelectionFailureRevision.value;
        final selecting = player.playVideo([selected], audio: true);
        final local =
            await preparer.started.future.timeout(const Duration(seconds: 3));
        expect((local as Video).downloadPlaybackOnly, isTrue);
        expect(preparer.skippedDownloads['x'], isFalse);
        expect(requests, isEmpty);

        final first = preparer.requests['x']!;
        first
            .completeError(const ManualMusicSourceFailure('local unavailable'));
        await Future.any([selecting, started.future])
            .timeout(const Duration(seconds: 3));
        expect(
            requests, [Uri.parse('${server.url}/api/v1/videos/x?local=true')]);
        expect(player.state.currentlyPlaying, same(original));
        expect(player.state.mediaCommand, same(command));
        expect(player.state.isPlaying, isTrue);
        expect(handler.mediaItem.value?.id, 'a');

        response.complete();
        await until(() => !identical(preparer.requests['x'], first));
        expect(preparer.skippedDownloads['x'], isTrue);
        preparer.requests['x']!.complete(true);
        await selecting;
        final committed = player.state.currentlyPlaying!;
        expect(committed.videoId, 'x');
        expect(committed.downloadPlaybackOnly, isFalse);
        expect(committed.musicMetadata?.artist, 'Band');
        expect(requests, hasLength(1));
        expect(handler.mediaItem.value?.id, 'x');
        expect(player.musicSelectionFailureRevision.value, failure);
      });

      test('playlist ownership and duplicate occurrences change together',
          () async {
        final reference = PlaylistReference(
            kind: PlaylistSourceKind.public,
            playlistId: 'PLnew',
            profileId: db.profileId);
        final songs = assignPlaylistEntryIds([
          song('x').copyWith(index: 0),
          song('y').copyWith(index: 1),
          song('x').copyWith(index: 2)
        ]);
        final selecting = player.playPlaylist(songs,
            audio: true, reference: reference, startIndex: 2);
        final entry =
            await preparer.started.future.timeout(const Duration(seconds: 3));
        final id = playbackQueueId(entry);
        expect(id, playbackQueueId(songs.last));
        expect(player.playlistReference, isNull);
        expect(player.state.currentQueueId, 'a');
        expect(player.state.playQueue, ['b', 'c']);
        preparer.requests[id]!.complete(true);
        await selecting;
        expect(player.playlistReference, reference);
        expect(player.state.currentQueueId, id);
        expect(player.state.playedVideos, songs.take(2).map(playbackQueueId));
        expect(player.state.playQueue, isEmpty);
      });

      for (final rawIndex in [false, true]) {
        test(
            'a row reached by natural EOF already satisfies its pending tap '
            '(raw index=$rawIndex)', () async {
          final selecting = rawIndex
              ? handler.skipToQueueItem(1)
              : player.selectQueueOccurrence('b');
          await until(() => preparer.requests.containsKey('b'));
          player.setEvent(const MediaEvent(state: MediaState.completed));
          await until(() => player.state.currentQueueId == 'b');
          final command = player.state.mediaCommand;
          final generation = player.backendPlaybackGeneration;
          preparer.requests['b']!.complete(true);
          await selecting;
          expect(player.state.currentQueueId, 'b');
          expect(player.state.mediaCommand, same(command));
          expect(player.backendPlaybackGeneration, generation);
          expect(player.state.playQueue, ['c']);
        });
      }

      test('a shuffled notification selection records the last audible song',
          () async {
        await player.toggleMusicQueueShuffle(expectedShuffled: false);
        expect(player.musicQueueShuffled, isTrue);
        player.moveQueueOccurrence('b', beforeId: 'c');
        final selecting = handler.skipToQueueItem(2);
        await until(() => preparer.requests.containsKey('c'));
        player.setEvent(const MediaEvent(state: MediaState.completed));
        await until(() => player.state.currentQueueId == 'b');
        preparer.requests['c']!.complete(true);
        await selecting;
        expect(player.state.currentQueueId, 'c');
        expect(player.state.playedVideos, ['a', 'b']);
        expect(player.state.playQueue, isEmpty);
      });

      test('a saved-song selection keeps the online queue until admission',
          () async {
        final saved = [
          for (final track in offlineSongs.take(2))
            track.copyWith(
                profileId: db.profileId,
                musicMetadata:
                    MusicMetadata(title: track.title, artist: 'Band'))
        ];
        for (final track in saved) {
          await db.upsertDownload(track);
        }
        final selecting = player.playOfflineVideos(saved, startIndex: 1);
        final entry =
            await preparer.started.future.timeout(const Duration(seconds: 3));
        expect(entry, isA<DownloadedVideo>());
        expect(entry.videoId, saved.last.videoId);
        expect(player.state.currentQueueId, 'a');
        expect(player.state.videos.map(playbackQueueId), ['a', 'b', 'c']);
        expect(player.state.offlineVideos, isEmpty);
        preparer.requests[entry.videoId]!.complete(true);
        await selecting;
        expect(
            player.state.offlineCurrentlyPlaying?.videoId, saved.last.videoId);
        expect(player.state.offlineVideos, saved);
        expect(player.state.playedVideos, [saved.first.videoId]);
        expect(player.state.videos, isEmpty);
        expect(catalog.requests, isNot(contains(saved.last.videoId)));
      });

      for (final change in [
        'none',
        'owner',
        'remove',
        'replace',
        'supersede'
      ]) {
        test('Shuffle all downloads rechecks before decoder commit ($change)',
            () async {
          final files = await storeMusicDownloads();
          final previous = player.state;
          final generation = player.backendPlaybackGeneration;
          var current = true;
          final selecting =
              player.shuffleMusicDownloads(files, isCurrent: () => current);
          final entry =
              await preparer.started.future.timeout(const Duration(seconds: 3));
          final other =
              files.firstWhere((file) => file.videoId != entry.videoId);
          expect(player.state, same(previous));
          Future<void>? newer;
          switch (change) {
            case 'owner':
              current = false;
            case 'remove':
              await db.deleteDownload(other);
            case 'replace':
              await db.upsertDownload(
                  other.copyWith(storageUri: 'content://test/replaced'));
            case 'supersede':
              newer = player.playVideo([song('newer')], audio: true);
              await until(() => preparer.requests.containsKey('newer'));
          }
          preparer.requests[entry.videoId]!.complete(true);
          await selecting;
          if (change == 'none') {
            expect(player.state.currentQueueId, entry.videoId);
            expect(player.state.offlineVideos.map(playbackQueueId),
                unorderedEquals(files.map((file) => file.videoId)));
            expect(player.state.playQueue,
                player.state.offlineVideos.skip(1).map(playbackQueueId));
          } else {
            expect(player.state, same(previous));
            expect(player.backendPlaybackGeneration, generation);
            expect(db.getPlaybackHistory(PlaybackHistoryOrigin.music), isEmpty);
          }
          if (newer != null) {
            expect(preparer.current['newer']!(), isTrue);
            preparer.requests['newer']!.complete(true);
            await newer;
            expect(player.state.currentQueueId, 'newer');
          }
        });
      }

      for (final externalSkip in [false, true]) {
        test(
            externalSkip
                ? 'notification Next cancels a pending library selection'
                : 'the current queue can finish a song while a different selection prepares',
            () async {
          final selecting =
              player.playVideo([song('x'), song('y')], audio: true);
          await until(() => preparer.requests.containsKey('x'));
          if (externalSkip) {
            await handler.skipToNext();
          } else {
            player.setEvent(const MediaEvent(state: MediaState.completed));
          }
          await until(() => player.state.currentQueueId == 'b');
          expect(player.state.playQueue, ['c']);
          expect(preparer.current['x']!(), !externalSkip);
          preparer.requests['x']!.complete(true);
          await selecting;
          expect(player.state.currentQueueId, externalSkip ? 'b' : 'x');
          expect(player.state.playQueue, externalSkip ? ['c'] : ['y']);
          expect(player.state.playedVideos, externalSkip ? ['a'] : isEmpty);
        });
      }
    });

    for (final automatic in [false, true]) {
      test('joins the pending next song with automatic=$automatic', () async {
        final gate = catalog.blocked['b'] = Completer<void>();
        await open(['a', 'b', 'c']);
        await until(() => catalog.requests.contains('b'));
        expect(catalog.requests, ['b']);
        expect(player.state.currentQueueId, 'a');

        final next = player.stream.firstWhere((s) => s.currentQueueId == 'b');
        final generation = player.backendPlaybackGeneration;
        if (automatic) {
          player.setEvent(const MediaEvent(state: MediaState.completed));
        } else {
          player.playNext();
        }
        await until(() => player.backendPlaybackGeneration != generation);
        gate.complete();
        await next.timeout(const Duration(seconds: 3));
        expect(catalog.requests.where((id) => id == 'b'), hasLength(1));
        expect(player.state.currentlyPlaying?.playbackSourceId,
            same(catalog.sources['b']));
        reportFirstAudio();
        await until(() => readyIds().toSet().containsAll(['a', 'c']));
        expect(ready, hasLength(2));
        expect(player.state.playedVideos, ['a']);
        expect(player.state.playQueue, ['c']);
      });
    }

    for (final errorsBeforeGrace in [false, true]) {
      test(
          'rolling metadata falls back to selected playback '
          '(early error=$errorsBeforeGrace)', () async {
        await configurePreparation(MusicPreparationStatus.openingFailed);
        final lookup = _HeldRollingLookup();
        service = catalog = lookup;
        await open(['a', 'b']);
        player.setMusicOpeningPlaybackReady(true);
        await lookup.started.future.timeout(const Duration(seconds: 3));
        expect(lookup.requests, ['b']);

        final selected =
            player.stream.firstWhere((s) => s.currentQueueId == 'b');
        final generation = player.backendPlaybackGeneration;
        player.playNext();
        await until(() => player.backendPlaybackGeneration != generation);
        if (errorsBeforeGrace) lookup.finish.complete();

        await selected.timeout(const Duration(seconds: 2));
        expect(lookup.requests.where((id) => id == 'b'), hasLength(2));
        expect(lookup.aborted, !errorsBeforeGrace);
        expect(player.state.currentlyPlaying?.playbackSourceId,
            same(lookup.sources['b']));
        expect(player.state.playedVideos, ['a']);
      });
    }

    for (final status in [401, 403, 429]) {
      test('a joined rolling $status is authoritative without Retry-After',
          () async {
        await configurePreparation(MusicPreparationStatus.openingFailed);
        final lookup = _HeldRollingLookup(
            failure:
                InvidiousServiceError('Request denied', statusCode: status));
        service = catalog = lookup;
        await open(['a', 'b']);
        player.setMusicOpeningPlaybackReady(true);
        await lookup.started.future.timeout(const Duration(seconds: 3));
        final selected = player.selectQueueOccurrence('b');
        expect(lookup.isCurrent?.call(), isTrue);
        lookup.finish.complete();
        await selected.timeout(const Duration(seconds: 2));

        expect(lookup.requests, ['b']);
        expect(lookup.aborted, isFalse);
        expect(player.musicSelectionFeedback.value?.failed, isTrue);
      });
    }

    test('a queue preparation reset cancels retired metadata', () async {
      await configurePreparation(MusicPreparationStatus.openingFailed);
      final lookup = _HeldRollingLookup();
      service = catalog = lookup;
      await open(['a', 'b']);
      player.setMusicOpeningPlaybackReady(true);
      await lookup.started.future.timeout(const Duration(seconds: 3));

      policy.value = MusicPrefetchAdmission.waitingForWifi;
      await until(() => lookup.aborted);
      expect(lookup.requests, ['b']);
      expect(player.state.currentQueueId, 'a');
    });

    test('a queue preparation reset preserves a live joined lookup', () async {
      await configurePreparation(MusicPreparationStatus.openingFailed);
      final lookup = _HeldRollingLookup(succeeds: true);
      service = catalog = lookup;
      await open(['a', 'b']);
      player.setMusicOpeningPlaybackReady(true);
      await lookup.started.future.timeout(const Duration(seconds: 3));
      final selected = player.selectQueueOccurrence('b');

      policy.value = MusicPrefetchAdmission.waitingForWifi;
      expect(lookup.aborted, isFalse);
      expect(lookup.isCurrent?.call(), isTrue);
      lookup.finish.complete();
      await selected.timeout(const Duration(seconds: 2));
      expect(lookup.requests, ['b']);
      expect(player.state.currentlyPlaying?.playbackSourceId,
          same(lookup.sources['b']));
    });

    test('a preloaded next song uses the retry limit saved before activation',
        () async {
      final selector = BackendSelector('ROUTE',
          const [BackendOption('0', 'First'), BackendOption('1', 'Second')]);
      final selected =
          selector.withSelection(await db.getCurrentlySelectedServer(), '0');
      await db.upsertServer(selected);
      await open(['a', 'b']);
      await until(() => readyIds().contains('b'));
      final warmed = ready.single as Video;
      expect(warmed.playbackConnection?.backendRetryLimit, 2);
      expect(warmed.playbackConnection?.canRetry, isTrue);

      await PlaybackInstanceFallback.saveBackendRetries(db, 0);
      final next = player.stream.firstWhere((s) => s.currentQueueId == 'b');
      player.playNext();
      final playing =
          (await next.timeout(const Duration(seconds: 3))).currentlyPlaying!;
      expect(catalog.requests.where((id) => id == 'b'), hasLength(2));
      expect(playing.playbackSourceId, isNot(same(warmed.playbackSourceId)));
      expect(playing.playbackConnection?.backendRetryLimit, 0);
      expect(playing.playbackConnection?.canRetry, isFalse);
    });

    test('Music queue uses the pinned primary and refreshes future admissions',
        () async {
      const primary = Server(
          id: 'music-primary',
          url: 'https://music-primary.example',
          customHeaders: {'X-Account-Route': 'C'});
      const backupOne =
          Server(id: 'music-backup-one', url: 'https://backup-one.example');
      const backupTwo =
          Server(id: 'music-backup-two', url: 'https://backup-two.example');
      for (final account in [primary, backupOne, backupTwo]) {
        await db.upsertServer(account);
      }
      Future<void> choose(Server backup) => InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(primary),
              backups: [InstanceActivityPreferences.choiceId(backup)]));

      await choose(backupOne);
      const first = 'firstsong01';
      const next = 'secondsong2';
      final requests = <(String, String?, String)>[];
      final client = MockClient((request) async {
        final id = request.url.pathSegments.last;
        expect(request.url.path, '/api/v1/videos/$id');
        requests
            .add((request.url.origin, request.headers['x-account-route'], id));
        return http.Response(
            jsonEncode({
              'videoId': id,
              'title': id,
              'isListed': true,
              'formatStreams': [],
              'adaptiveFormats': [
                {
                  'url': '${request.url.origin}/stream/$id',
                  'itag': '140',
                  'type': 'audio/mp4',
                  'bitrate': '128000',
                  'clen': '1000',
                  'lmt': '1',
                  'projectionType': 'RECTANGULAR',
                },
              ],
            }),
            200,
            request: request,
            headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      service = Service(httpClient: client);
      await player.playVideo([
        for (final id in [first, next])
          Video(
              videoId: id,
              isListed: true,
              musicMetadata: MusicMetadata(title: id, artist: 'Artist')),
      ], audio: true, fromMusic: true);
      reportFirstAudio();
      final playing = player.state.currentlyPlaying!;
      await until(() => readyIds().contains(next));
      final warmed = ready.whereType<Video>().single;
      expect(warmed.playbackConnection?.activityRoute?.backups.single.accountId,
          backupOne.accountId);

      await choose(backupTwo);
      await until(() => ready.whereType<Video>().any((video) =>
          video.playbackConnection?.activityRoute?.backups.single.accountId ==
          backupTwo.accountId));
      expect(player.state.currentlyPlaying, same(playing));
      final switched =
          player.stream.firstWhere((s) => s.currentQueueId == next);
      player.playNext();
      final current = (await switched.timeout(const Duration(seconds: 3)))
          .currentlyPlaying!;
      expect(current.playbackConnection?.server.accountId, primary.accountId);
      expect(
          current.playbackConnection?.activityRoute?.backups.single.accountId,
          backupTwo.accountId);
      expect(
          current.adaptiveFormats?.single.url, '${primary.url}/stream/$next');
      expect(requests.first, (primary.url, 'C', first));
      expect(requests.where((request) => request.$3 == next),
          hasLength(greaterThanOrEqualTo(2)));
      expect(requests.map((request) => (request.$1, request.$2)),
          everyElement((primary.url, 'C')));
      expect((await db.getCurrentlySelectedServer()).url,
          'https://instance.example');
    });

    for (final (primaryStatus, backupStatus) in [(500, 200), (503, 408)]) {
      test(
          'Music follows saved backup order after metadata '
          '$primaryStatus then $backupStatus', () async {
        const primary =
            Server(id: 'music-primary', url: 'https://music.example');
        const first =
            Server(id: 'music-first', url: 'https://music-first.example');
        const second =
            Server(id: 'music-second', url: 'https://music-second.example');
        for (final account in [primary, first, second]) {
          await db.upsertServer(account);
        }
        await InstanceActivityPreferences.save(
            db,
            InstanceActivity.music,
            InstanceActivityPreference(
                primaryChoice: InstanceActivityPreferences.choiceId(primary),
                backups: [
                  InstanceActivityPreferences.choiceId(first),
                  InstanceActivityPreferences.choiceId(second),
                ]));
        final selected = await db.getCurrentlySelectedServer();
        const id = 'musicsong01';
        final requests = <String>[];
        final client = MockClient((request) async {
          expect(request.url.path, '/api/v1/videos/$id');
          final origin = request.url.origin;
          requests.add(origin);
          final status = {
            primary.url: primaryStatus,
            first.url: backupStatus,
            second.url: 200,
          }[origin]!;
          return http.Response(
              jsonEncode(status == 200
                  ? {
                      'videoId': id,
                      'title': 'Song',
                      'isListed': true,
                      'adaptiveFormats': [
                        {
                          'url': '$origin/stream/$id',
                          'itag': '140',
                          'type': 'audio/mp4',
                          'bitrate': '128000',
                          'clen': '1000',
                          'lmt': '1',
                          'projectionType': 'RECTANGULAR',
                        },
                      ],
                    }
                  : {'error': 'Metadata request failed'}),
              status,
              request: request,
              headers: {'content-type': 'application/json'});
        });
        addTearDown(client.close);
        service = Service(httpClient: client, wait: (_) async {});

        await player.playVideo(const [
          Video(
              videoId: id,
              isListed: true,
              musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist')),
        ], audio: true, fromMusic: true);

        final expected = backupStatus == 200 ? first : second;
        expect(requests, [
          primary.url,
          if (primaryStatus == 500) primary.url,
          first.url,
          if (backupStatus != 200) second.url
        ]);
        final playing = player.state.currentlyPlaying;
        expect(playing?.videoId, id);
        expect(
            playing?.playbackConnection?.server.accountId, expected.accountId);
        expect(
            playing?.adaptiveFormats?.single.url, '${expected.url}/stream/$id');
        expect(await db.getCurrentlySelectedServer(), selected);
        expect(
            InstanceActivityPreferences.preference(db, InstanceActivity.music)
                .primaryChoice,
            InstanceActivityPreferences.choiceId(primary));
      });
    }

    test('resolves both neighbors by occurrence without warming distant songs',
        () async {
      await open(['a', 'b', 'c', 'b', 'e'], index: 2);
      final queue = player.state.videos.map(playbackQueueId).toList();
      final adjacent = [queue[3], queue[1]];
      await until(() => readyIds().toSet().containsAll(adjacent));
      expect(readyIds(), unorderedEquals(adjacent));
      expect(catalog.requests.toSet(), {'b'});

      final back =
          player.stream.firstWhere((s) => s.currentQueueId == queue[1]);
      player.playPrevious();
      await back.timeout(const Duration(seconds: 3));
      expect(player.state.currentQueueId, queue[1]);
      expect(player.state.playQueue.first, queue[2]);
    });

    test('discarding a pending neighbor cannot replace its reordered successor',
        () async {
      final stale = catalog.blocked['b'] = Completer<void>();
      await open(['a', 'b', 'c', 'd']);
      await until(() => catalog.requests.contains('b'));
      player.moveQueueOccurrence('c', beforeId: 'b');
      player.removeVideoFromQueue('b');
      stale.complete();
      await until(() => readyIds().contains('c'));
      expect(readyIds(), ['c']);
      expect(catalog.requests.where((id) => id == 'd'), isEmpty);

      final next = player.stream.firstWhere((s) => s.currentQueueId == 'c');
      player.playNext();
      await next.timeout(const Duration(seconds: 3));
      expect(catalog.requests.where((id) => id == 'c'), hasLength(1));
    });

    test('a new swipe immediately after a completed transition is accepted',
        () async {
      await open(['a', 'b', 'c']);
      await until(() => readyIds().contains('b'));
      final forward = player.stream.firstWhere((s) => s.currentQueueId == 'b');
      player.playNext();
      await forward.timeout(const Duration(seconds: 3));
      final backward = player.stream.firstWhere((s) => s.currentQueueId == 'a');
      player.playPrevious();
      await backward.timeout(const Duration(seconds: 3));
      expect(player.state.playQueue, ['b', 'c']);
    });

    test('skipping again during a slow open keeps both occurrences in history',
        () async {
      final held = catalog.blocked['b'] = Completer<void>();
      await open(['a', 'b', 'c']);
      await until(() => catalog.requests.contains('b'));
      player.playNext();
      expect(player.openingMusicEntry?.videoId, 'b');
      final changed = player.stream.firstWhere((s) => s.currentQueueId == 'c');
      player.playNext();
      expect(player.openingMusicEntry?.videoId, 'c');
      held.complete();
      await changed.timeout(const Duration(seconds: 3));
      expect(player.state.playedVideos, ['a', 'b']);
      expect(player.state.playQueue, isEmpty);
      expect(player.adjacentMusicEntry(previous: true)?.videoId, 'b');
    });

    test('preparation follows shuffle order rather than catalog order',
        () async {
      await settings.setShuffle(true);
      await open(['a', 'b', 'c', 'd', 'e'], index: 2);
      final upcoming = player.state.playQueue.toList();
      await until(() => readyIds().contains(upcoming.first));
      expect(readyIds(), [upcoming.first]);
      expect(catalog.requests, [upcoming.first]);
      player.moveQueueOccurrence(upcoming.last, beforeId: upcoming.first);
      await until(() => readyIds().contains(upcoming.last));
      expect(readyIds(), [upcoming.last]);
      expect(catalog.requests, [upcoming.first, upcoming.last]);
    });

    test('repeat-all warms the first occurrence at the end of a queue',
        () async {
      await settings.setRepeatMode(PlayerRepeat.repeatAll);
      await open(['a', 'b', 'c'], index: 2);
      await until(() => readyIds().toSet().containsAll(['a', 'b']));
      final first = player.stream.firstWhere((s) => s.currentQueueId == 'a');
      player.setEvent(const MediaEvent(state: MediaState.completed));
      await first.timeout(const Duration(seconds: 3));
      expect(catalog.requests.where((id) => id == 'a'), hasLength(1));
    });

    test('repeat-one loops on completion and uses the prepared next on a swipe',
        () async {
      await settings.setRepeatMode(PlayerRepeat.repeatOne);
      await open(['a', 'b']);
      await until(() => readyIds().contains('b'));
      player.seek(const Duration(seconds: 1));
      player.setEvent(const MediaEvent(state: MediaState.completed));
      expect(player.state.currentQueueId, 'a');
      expect(player.state.position, Duration.zero);
      expect(player.state.playQueue, ['b']);
      final replay = player.state.mediaCommand;
      player.setEvent(const MediaEvent(state: MediaState.completed));
      expect(player.state.mediaCommand, same(replay));

      final changed = player.stream.firstWhere((s) => s.currentQueueId == 'b');
      player.playNext();
      await changed.timeout(const Duration(seconds: 3));
      expect(player.state.currentlyPlaying?.playbackSourceId,
          same(catalog.sources['b']));
      expect(catalog.requests.where((id) => id == 'b'), hasLength(1));
      expect(player.adjacentMusicEntry(previous: false), isNull);
      player.seek(const Duration(seconds: 1));
      player.playNext();
      expect(player.state.currentQueueId, 'b');
      expect(player.state.position, Duration.zero);
    });

    for (final repeat in [PlayerRepeat.repeatOne, PlayerRepeat.repeatAll]) {
      test('a single-song $repeat loop retains the Android playback session',
          () async {
        await settings.setRepeatMode(repeat);
        await open(['a']);
        final original = player.state.mediaCommand;
        player.setEvent(const MediaEvent(state: MediaState.completed));
        expect(handler.playbackState.value.playing, isTrue);
        expect(handler.playbackState.value.processingState,
            AudioProcessingState.buffering);
        if (repeat == PlayerRepeat.repeatAll) {
          // Repeat-all reinstalls the occurrence before its decoder can play.
          await until(() => player.state.mediaCommand != original);
        }
        player.setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.play));
        expect(handler.playbackState.value.processingState,
            AudioProcessingState.ready);
      });
    }

    test('duplicate completion callbacks consume a single queue occurrence',
        () async {
      final held = catalog.blocked['b'] = Completer<void>();
      await open(['a', 'b', 'c']);
      await until(() => catalog.requests.contains('b'));
      final changed = player.stream.firstWhere((s) => s.currentQueueId == 'b');
      player.setEvent(const MediaEvent(state: MediaState.completed));
      player.setEvent(const MediaEvent(state: MediaState.completed));
      expect(player.openingMusicEntry?.videoId, 'b');
      held.complete();
      await changed.timeout(const Duration(seconds: 3));
      reportFirstAudio();
      await until(() => readyIds().contains('c'));
      expect(player.state.currentQueueId, 'b');
      expect(player.state.playedVideos, ['a']);
      expect(player.state.playQueue, ['c']);
    });

    const sleepDeadline = Duration(minutes: 5);
    const timedSleep = SleepTimer(duration: sleepDeadline, stopVideo: false);
    const trackStarted =
        MediaEvent(state: MediaState.playing, type: MediaEventType.play);
    const trackFinished = MediaEvent(state: MediaState.completed);

    testWidgets('finish-song sleep attaches to the song playing at expiry',
        (tester) async {
      await tester.runAsync(() => open(['a', 'b', 'c']));
      player.sleep(timedSleep, finishSong: true);
      await tester.runAsync(() async {
        player.setEvent(trackFinished);
        await until(() => player.state.currentQueueId == 'b');
        player.setEvent(trackStarted);
      });
      expect(player.automaticMusicSuccessor?.videoId, 'c');

      await tester.pump(sleepDeadline);
      expect(player.state.hasTimer, isTrue);
      expect(player.state.isPlaying, isTrue);
      expect(player.automaticMusicSuccessor, isNull);

      await tester.runAsync(() async {
        await settings.setRepeatMode(PlayerRepeat.repeatOne);
        player.setEvent(trackFinished);
        player.setEvent(trackFinished);
      });
      expect(player.state.hasTimer, isFalse);
      expect(player.state.isPlaying, isFalse);
      expect(player.state.mediaCommand?.type, MediaCommandType.pause);
      expect(player.state.currentQueueId, 'b');
      expect(player.state.playQueue, ['c']);
    });

    for (final expired in [false, true]) {
      testWidgets(
          'cancel finish-song sleep ${expired ? 'after' : 'before'} expiry',
          (tester) async {
        await tester.runAsync(() => open(['a', 'b']));
        player.sleep(timedSleep, finishSong: true);
        if (expired) {
          await tester.pump(sleepDeadline);
          expect(player.automaticMusicSuccessor, isNull);
        }
        player.cancelSleep();
        if (!expired) await tester.pump(sleepDeadline);

        expect(player.state.hasTimer, isFalse);
        expect(player.automaticMusicSuccessor?.videoId, 'b');
        await tester.runAsync(() async {
          player.setEvent(trackFinished);
          await until(() => player.state.currentQueueId == 'b');
          player.setEvent(trackStarted);
        });
        expect(player.state.isPlaying, isTrue);
      });
    }

    testWidgets('skipping after expiry selects the next song paused',
        (tester) async {
      await tester.runAsync(() => open(['a', 'b', 'c']));
      player.sleep(timedSleep, finishSong: true);
      await tester.runAsync(() async {
        await player.selectQueueOccurrence('b');
        player.setEvent(trackStarted);
      });
      await tester.pump(sleepDeadline);

      await tester.runAsync(() async {
        player.playNext();
        await until(() => player.state.currentQueueId == 'c');
      });
      expect(player.state.hasTimer, isFalse);
      expect(player.state.currentQueueId, 'c');
      expect(player.shouldStartPlayback, isFalse);
    });

    for (final sourceFails in [false, true]) {
      testWidgets(
          'finish-song sleep stops a switch still loading at expiry '
          '(source fails: $sourceFails)', (tester) async {
        late Completer<void> holdMetadata;
        await tester.runAsync(() {
          holdMetadata = catalog.blocked['b'] = Completer<void>();
          return open(['a', 'b']);
        });
        player.sleep(timedSleep, finishSong: true);

        await tester.runAsync(() async {
          unawaited(player.switchToVideo(player.state.videos.last));
          await until(() => player.playbackStatus == MediaState.loading);
        });
        expect(player.state.currentQueueId, 'a');
        await tester.pump(sleepDeadline);

        await tester.runAsync(() async {
          if (sourceFails) {
            catalog.failures['b'] = StateError('Source unavailable');
          }
          holdMetadata.complete();
          await until(() => player.state.currentQueueId == 'b');
        });
        expect(player.state.currentQueueId, 'b');
        expect(player.state.hasTimer, isFalse);
        expect(player.shouldStartPlayback, isFalse);
        if (sourceFails) expect(player.playbackStatus, MediaState.error);
      });
    }

    testWidgets('finish-song sleep clears at expiry if playback is paused',
        (tester) async {
      await tester.runAsync(() => open(['a', 'b']));
      player.sleep(timedSleep, finishSong: true);
      await tester.runAsync(() async {
        player.pause();
        player.setEvent(const MediaEvent(
            state: MediaState.pause, type: MediaEventType.pause));
      });

      await tester.pump(sleepDeadline);
      expect(player.state.hasTimer, isFalse);
      expect(player.shouldStartPlayback, isFalse);
    });

    test('track sleep counts natural completions across manual navigation',
        () async {
      await open(['a', 'b', 'c', 'd']);
      player.sleepAfterTracks(2);
      await until(() => readyIds().contains('b'));
      player.playNext();
      await until(() => player.state.currentQueueId == 'b');
      expect(player.state.sleepTracksRemaining, 2);
      player.playPrevious();
      await until(() => player.state.currentQueueId == 'a');
      expect(player.state.sleepTracksRemaining, 2);
      await player.selectQueueOccurrence('b');
      expect(player.state.sleepTracksRemaining, 2);

      const started =
          MediaEvent(state: MediaState.playing, type: MediaEventType.play);
      const completed = MediaEvent(state: MediaState.completed);
      player.setEvent(started);
      expect(player.automaticMusicSuccessor?.videoId, 'c');
      player.setEvent(completed);
      player.setEvent(completed);
      await until(() => player.state.currentQueueId == 'c');
      expect(player.state.sleepTracksRemaining, 1);

      player.setEvent(started);
      expect(player.automaticMusicSuccessor, isNull);
      player.setEvent(completed);
      expect(player.state.hasTimer, isFalse);
      expect(player.state.sleepTracksRemaining, isNull);
      expect(player.state.mediaCommand?.type, MediaCommandType.pause);
      expect(player.state.currentQueueId, 'c');
      expect(player.state.playQueue, ['d']);
      expect(handler.playbackState.value.playing, isFalse);
    });

    for (final repeat in [PlayerRepeat.repeatOne, PlayerRepeat.repeatAll]) {
      test(
          'track sleep counts finished playthroughs of the same song ($repeat)',
          () async {
        await settings.setRepeatMode(repeat);
        await open(['a']);
        player.sleepAfterTracks(2);

        const completed = MediaEvent(state: MediaState.completed);
        final original = player.state.mediaCommand;
        player.setEvent(completed);
        expect(player.state.sleepTracksRemaining, 1);
        await until(() => player.state.mediaCommand != original);
        expect(player.state.currentQueueId, 'a');
        expect(handler.playbackState.value.playing, isTrue);

        player.setEvent(const MediaEvent(state: MediaState.ready));
        player.setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.play));
        player.setEvent(completed);
        expect(player.state.sleepTracksRemaining, isNull);
        expect(player.state.hasTimer, isFalse);
        expect(player.state.mediaCommand?.type, MediaCommandType.pause);
        expect(handler.playbackState.value.playing, isFalse);
      });
    }

    test('track sleep ignores repeated EOF when autoplay is disabled',
        () async {
      await settings.setAutoplayQueue(false);
      await open(['a', 'b']);
      player.sleepAfterTracks(2);

      const completed = MediaEvent(state: MediaState.completed);
      player.setEvent(completed);
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.miniDisplayChanged));
      player.setEvent(completed);
      expect(player.state.sleepTracksRemaining, 1);
      expect(player.state.currentQueueId, 'a');
      expect(player.state.playQueue, ['b']);
    });

    test('a missing saved-only neighbor never starts an online lookup',
        () async {
      await open(['before', 'current', 'missing'],
          index: 1, savedOnly: 'missing');
      await until(() => readyIds().contains('before'));
      expect(readyIds(), ['before']);
      expect(catalog.requests, ['before']);
      expect(player.state.currentQueueId, 'current');
    });

    test('a changed account rejects an old prepared source at promotion',
        () async {
      await open(['a', 'b']);
      await until(() => readyIds().contains('b'));
      final oldSource = (ready.single as Video).playbackSourceId;
      const replacement = Server(url: 'https://other.example');
      await db.upsertServer(replacement);
      await db.useServer(replacement);
      final next = player.stream.firstWhere((s) => s.currentQueueId == 'b');
      player.playNext();
      await next.timeout(const Duration(seconds: 3));
      expect(player.state.currentlyPlaying?.playbackSourceId,
          isNot(same(oldSource)));
      expect(player.state.currentlyPlaying?.playbackConnection?.server.url,
          replacement.url);
    });

    group('automatic song transitions', () {
      Future<void> openRunning() async {
        await open(['a', 'b', 'c']);
        player.setEvent(const MediaEvent(state: MediaState.playing));
        await until(() => readyIds().contains('b'));
      }

      Future<void> openWithGap() async {
        await settings.setSongTransitionMode(SongTransitionMode.pause);
        await settings.setSongTransitionSeconds(1);
        await openRunning();
      }

      test('only an eligible automatic successor may start a transition',
          () async {
        await openRunning();
        expect(player.automaticMusicSuccessor?.videoId, 'b');
        player.pause();
        expect(player.automaticMusicSuccessor, isNull);
        player.play();
        player.setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.play));
        expect(player.automaticMusicSuccessor?.videoId, 'b');
        await settings.setRepeatMode(PlayerRepeat.repeatOne);
        expect(player.automaticMusicSuccessor, isNull);
        await settings.setRepeatMode(PlayerRepeat.noRepeat);
        player.sleepAtEndOfTrack();
        expect(player.automaticMusicSuccessor, isNull);
        player.cancelSleep();
        await settings.setAutoplayQueue(false);
        expect(player.automaticMusicSuccessor, isNull);
        await settings.setAutoplayQueue(true);
        expect(player.automaticMusicSuccessor?.videoId, 'b');
        await player.selectQueueOccurrence('c');
        player.setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.play));
        expect(player.automaticMusicSuccessor, isNull);
      });

      for (final automatic in [true, false]) {
        test(
            'handoff identifies the incoming occurrence only for natural EOF (automatic=$automatic)',
            () async {
          final held = catalog.blocked['b'] = Completer<void>();
          await open(['a', 'b', 'c']);
          player.setEvent(const MediaEvent(state: MediaState.playing));
          await until(() => catalog.requests.contains('b'));
          final starting =
              player.stream.firstWhere((s) => s.currentQueueId == 'b');
          if (automatic) {
            player.setEvent(const MediaEvent(state: MediaState.completed));
          } else {
            player.playNext();
          }
          expect(player.isAutomaticMusicHandoffTo('b'), automatic);
          expect(player.isAutomaticMusicHandoffTo('a'), isFalse);
          expect(player.isAutomaticMusicHandoffTo('c'), isFalse);
          held.complete();
          await starting.timeout(const Duration(seconds: 3));
          player.playPrevious();
          expect(player.isAutomaticMusicHandoffTo('b'), isFalse);
          await until(() => player.state.currentQueueId == 'a');
        });
      }

      test('pause mode waits the configured gap after genuine completion',
          () async {
        await settings.setPreserveAlbumTransitions(true);
        await openWithGap();
        expect(handler.playbackState.value.playing, isTrue);
        final starting =
            player.stream.firstWhere((s) => s.currentQueueId == 'b');
        final elapsed = Stopwatch()..start();
        player.setEvent(const MediaEvent(state: MediaState.completed));
        expect(handler.playbackState.value.playing, isTrue);
        expect(handler.playbackState.value.processingState,
            AudioProcessingState.buffering);
        expect(player.state.currentQueueId, 'a');
        expect(player.openingMusicEntry, isNull);
        await starting.timeout(const Duration(seconds: 4));
        expect(elapsed.elapsedMilliseconds, greaterThanOrEqualTo(990));
        expect(player.state.playedVideos, ['a']);
        player.setEvent(const MediaEvent(state: MediaState.ready));
        expect(handler.playbackState.value.playing, isTrue);
        player.setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.play));
        expect(handler.playbackState.value.playing, isTrue);
        expect(handler.playbackState.value.processingState,
            AudioProcessingState.ready);
      });

      test('Next during an EOF gap keeps Android active until the next song',
          () async {
        await settings.setSongTransitionMode(SongTransitionMode.pause);
        await settings.setSongTransitionSeconds(10);
        await openRunning();
        player.setEvent(const MediaEvent(state: MediaState.completed));
        expect(player.state.currentQueueId, 'a');
        expect(handler.playbackState.value.playing, isTrue);

        await handler.skipToNext();
        await until(() => player.state.currentQueueId == 'b');
        expect(player.isAutomaticMusicHandoffTo('b'), isFalse);
        player.setEvent(const MediaEvent(state: MediaState.buffering));
        expect(handler.playbackState.value.playing, isTrue);
        expect(handler.playbackState.value.processingState,
            AudioProcessingState.buffering);

        await handler.pause();
        player.setEvent(const MediaEvent(state: MediaState.buffering));
        expect(handler.playbackState.value.playing, isFalse);
      });

      test('Previous during an EOF gap keeps Android active for the prior song',
          () async {
        await settings.setSongTransitionMode(SongTransitionMode.pause);
        await settings.setSongTransitionSeconds(10);
        await open(['a', 'b', 'c'], index: 1);
        player.setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.play));
        player.setEvent(const MediaEvent(state: MediaState.completed));
        expect(player.state.currentQueueId, 'b');
        expect(handler.playbackState.value.playing, isTrue);

        await handler.skipToPrevious();
        await until(() => player.state.currentQueueId == 'a');
        expect(player.isAutomaticMusicHandoffTo('a'), isFalse);
        player.setEvent(const MediaEvent(state: MediaState.buffering));
        expect(handler.playbackState.value.playing, isTrue);
        expect(handler.playbackState.value.processingState,
            AudioProcessingState.buffering);

        await handler.pause();
        player.setEvent(const MediaEvent(state: MediaState.buffering));
        expect(handler.playbackState.value.playing, isFalse);
      });

      test('Previous without an earlier song ends the EOF handoff', () async {
        await settings.setSongTransitionMode(SongTransitionMode.pause);
        await settings.setSongTransitionSeconds(10);
        await openRunning();
        player.setEvent(const MediaEvent(state: MediaState.completed));
        expect(handler.playbackState.value.playing, isTrue);

        await handler.skipToPrevious();
        player.setEvent(const MediaEvent(state: MediaState.buffering));
        expect(player.state.currentQueueId, 'a');
        expect(handler.playbackState.value.playing, isFalse);
      });

      test('album preservation bypasses the pause only for a matching release',
          () async {
        await settings.setSongTransitionMode(SongTransitionMode.pause);
        await settings.setSongTransitionSeconds(10);
        await settings.setPreserveAlbumTransitions(true);
        await open([
          'a',
          'b',
          'c'
        ], albumIds: {
          'a': 'OLAK5uy_a',
          'b': 'OLAK5uy_a',
          'c': 'OLAK5uy_b',
        });
        await until(() => readyIds().contains('b'));
        player.setEvent(const MediaEvent(state: MediaState.completed));
        await until(() => player.state.currentQueueId == 'b');
        reportFirstAudio();
        await until(() => readyIds().contains('c'));
        player.setEvent(const MediaEvent(state: MediaState.completed));
        expect(player.openingMusicEntry, isNull);
        expect(player.state.currentQueueId, 'b');
      });

      test('final Music song releases the playback service', () async {
        await openRunning();
        await player.selectQueueOccurrence('c');
        player.setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.play));
        player.setEvent(const MediaEvent(state: MediaState.completed));
        expect(handler.playbackState.value.playing, isFalse);
        expect(handler.playbackState.value.processingState,
            AudioProcessingState.completed);
      });

      for (final cancel in ['manual next', 'pause', 'seek', 'reorder']) {
        test('a $cancel cancels the previous end-of-song timer', () async {
          await openWithGap();
          player.setEvent(const MediaEvent(state: MediaState.completed));
          switch (cancel) {
            case 'manual next':
              player.playNext();
              expect(player.openingMusicEntry?.videoId, 'b');
              await until(() => player.state.currentQueueId == 'b');
            case 'pause':
              player.pause();
              expect(handler.playbackState.value.playing, isFalse);
            case 'seek':
              player.seek(Duration.zero);
              expect(handler.playbackState.value.playing, isFalse);
            case 'reorder':
              player.moveQueueOccurrence('c', beforeId: 'b');
              expect(handler.playbackState.value.playing, isFalse);
              player.moveQueueOccurrence('b', beforeId: 'c');
          }
          await Future<void>.delayed(const Duration(milliseconds: 1100));
          expect(
              player.state.currentQueueId, cancel == 'manual next' ? 'b' : 'a');
          expect(player.state.playQueue.first,
              cancel == 'manual next' ? 'c' : 'b');
        });
      }
    });

    test('explicit downloaded neighbors stay offline', () async {
      final downloads = ['x', 'y', 'z']
          .map((id) => DownloadedVideo(
              videoId: id,
              profileId: db.profileId,
              title: id,
              lengthSeconds: 60,
              quality: 'audio',
              audioOnly: true,
              downloadComplete: true,
              musicMetadata: MusicMetadata(title: id, artist: 'Artist')))
          .toList();
      await player.playOfflineVideos(downloads);
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      await until(() => readyIds().contains('y'));
      expect(ready.single, isA<DownloadedVideo>());
      final next = player.stream.firstWhere((s) => s.currentQueueId == 'y');
      player.setEvent(const MediaEvent(state: MediaState.completed));
      await next.timeout(const Duration(seconds: 3));
      await until(() => readyIds().toSet().containsAll(['x', 'z']));
      expect(ready, everyElement(isA<DownloadedVideo>()));
      expect(catalog.requests, isEmpty);
    });
  });
  for (final shuffle in [false, true]) {
    test(
        'Muzza timeline selection retains moved occurrences (shuffle=$shuffle)',
        () async {
      await player
          .playVideo([videos[0], videos[1], videos[0], videos[2]], audio: true);
      final keys = player.state.videos.map(playbackQueueId).toList();
      await settings.setShuffle(shuffle);
      final current = player.state.currentlyPlaying;
      final command = player.state.mediaCommand;
      player.moveQueueOccurrence(keys[2], beforeId: keys[1]);
      expect(player.state.currentlyPlaying, same(current));
      expect(player.state.mediaCommand, same(command));
      expect(player.state.playedVideos, isEmpty);
      expect(player.state.playQueue, [keys[2], keys[1], keys[3]]);

      // The earlier duplicate remains a different occurrence in Previous.
      await player.selectQueueOccurrence(keys[1]);
      expect(player.state.currentQueueId, keys[1]);
      expect(player.state.playedVideos, [keys[0], keys[2]]);
      expect(player.state.playQueue, [keys[3]]);
      final previous =
          player.stream.firstWhere((state) => state.currentQueueId == keys[2]);
      player.playPrevious();
      await previous.timeout(const Duration(seconds: 2));
      expect(player.state.playedVideos, [keys[0]]);
      expect(player.state.playQueue, [keys[1], keys[3]]);
    });
  }
}
