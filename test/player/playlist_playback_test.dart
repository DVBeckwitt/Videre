import 'dart:async';
import 'dart:convert';

import 'package:audio_service/audio_service.dart' show AudioProcessingState;
import 'package:audio_session/audio_session.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/media_handler.dart';
import 'package:clipious/music/models/device_playlist_track.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/models/song_transition.dart';
import 'package:clipious/music/services/invidious_music_catalog_service.dart';
import 'package:clipious/music/services/local_music_library.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_playlist_versions.dart';

import 'package:clipious/player/audio_playback_sources.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/models/playback_session.dart';
import 'package:clipious/player/models/playback_session_persistence.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/playlists/services/playlist_load_session.dart';
import 'package:clipious/playlists/services/playlist_progress.dart';
import 'package:clipious/playlists/states/playlist.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/models/music_unavailable_song_action.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter_bloc/flutter_bloc.dart' show Change;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart' show ProgressiveAudioSource;

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';
import '../music/music_recommendation_playability_fixture.dart';

class _MetadataService extends Service {
  final requests = <String>[];
  final musicRequests = <String>[];
  final playlistRequests = <int>[];
  final playlistPages = <int, Playlist>{};
  final unavailableAttempts = <String, int>{};
  String? heldVideoId;
  Completer<Video>? heldMetadata;
  Completer<void>? heldRequested;

  @override
  Future<Playlist> getPublicPlaylists(String playlistId,
      {int? page,
      bool saveLastSeen = true,
      Server? serverOverride,
      bool enrichResults = true}) async {
    playlistRequests.add(page ?? 1);
    return playlistPages[page ?? 1]!;
  }

  @override
  Future<Video> getVideo(String videoId,
      {Server? serverOverride,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) async {
    requests.add(videoId);
    return _metadata(videoId);
  }

  @override
  Future<Video> getMusicVideo(String videoId,
      {Server? serverOverride,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) async {
    musicRequests.add(videoId);
    return _metadata(videoId);
  }

  Future<Video> _metadata(String videoId) async {
    if (videoId == heldVideoId && heldMetadata != null) {
      heldRequested?.complete();
      return heldMetadata!.future;
    }
    final remaining = unavailableAttempts[videoId] ?? 0;
    if (remaining > 0) {
      unavailableAttempts[videoId] = remaining - 1;
      throw InvidiousServiceError('Video unavailable',
          statusCode: 404, errorCode: 'Video unavailable');
    }
    return Video(
        videoId: videoId,
        lengthSeconds: 100,
        formatStreams: [],
        adaptiveFormats: []);
  }
}

class _AlternateCatalog extends MusicCatalogService {
  final requests = <String>[];
  MusicAlternateUploadResult result =
      const MusicAlternateUploadResult(MusicAlternateUploadStatus.exhausted);

  @override
  Future<MusicAlternateUploadResult> prepareAlternateUpload(Video original,
      {required bool Function() isCurrent, Server? expectedServer}) async {
    requests.add(original.videoId);
    return result;
  }
}

class _MediaSessionPlayer extends PlayerCubit {
  _MediaSessionPlayer(super.initialState, super.settings);

  Completer<void>? completionStarted;
  Completer<void>? releaseCompletion;
  void Function(MediaCommand)? onNewCommand;

  @override
  Future<void> onReady() async {}

  @override
  void onChange(Change<PlayerState> change) {
    super.onChange(change);
    final command = change.nextState.mediaCommand;
    if (command != null &&
        !identical(command, change.currentState.mediaCommand)) {
      onNewCommand?.call(command);
    }
  }

  @override
  Future<void> saveProgress(int timeInSeconds) async {
    if (timeInSeconds == 100 && releaseCompletion != null) {
      if (!completionStarted!.isCompleted) completionStarted!.complete();
      await releaseCompletion!.future;
    }
    await super.saveProgress(timeInSeconds);
  }
}

class _Pages extends PlaylistLoadSession {
  final controller = StreamController<PlaylistLoadSnapshot>.broadcast();
  Playlist value;
  bool finished = false;
  int owners = 0;
  Object? failure;
  Server? restrictedOrigin;

  @override
  bool get isSourceRestricted => restrictedOrigin != null;

  @override
  Video watchEntry(Video video) =>
      WatchVideoSelection.bind(video, restrictedOrigin);

  @override
  Object? get error => failure;

  _Pages(this.value, PlaylistReference reference)
      : super(playlist: value, database: db, reference: reference);

  @override
  Playlist get playlist => value;
  @override
  bool get complete => finished;
  @override
  bool get loading => !finished && failure == null;
  @override
  Stream<PlaylistLoadSnapshot> get changes => controller.stream;
  @override
  void retain() => owners++;
  @override
  void release() => owners--;

  @override
  Future<void> retry() async {
    if (failure != null) publish(value.videos);
  }

  void publish(List<Video> videos, {bool complete = false, Object? error}) {
    value = value.copyWith(videos: videos);
    finished = complete;
    failure = error;
    controller.add(PlaylistLoadSnapshot(value,
        loading: loading, complete: complete, error: error));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late PlayerCubit player;
  late _MetadataService metadata;
  late Service previousService;
  late PlaylistReference reference;
  const entries = [
    Video(videoId: 'a', index: 0, lengthSeconds: 100),
    Video(videoId: 'b', index: 1, lengthSeconds: 100),
    Video(videoId: 'a', index: 2, lengthSeconds: 100),
    Video(videoId: 'c', index: 3, lengthSeconds: 100),
  ];

  setUp(() async {
    previousService = service;
    service = metadata = _MetadataService();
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
    app_main.mediaHandler = MediaHandler(player);
    reference = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: 'PLtest',
        profileId: db.profileId);
  });

  tearDown(() async {
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
    service = previousService;
  });

  test('a middle occurrence starts atomically with previous and next intact',
      () async {
    await player.playPlaylist(entries, reference: reference, startIndex: 1);
    final ids = player.state.videos.map(playbackQueueId).toList();
    expect(metadata.requests, ['b']);
    expect(player.state.currentQueueId, ids[1]);
    expect(player.state.playedVideos, [ids[0]]);
    expect(player.state.playQueue.toList(), [ids[2], ids[3]]);
    expect(ids.toSet(), hasLength(4));
    final checkpoint =
        PlaylistProgressService.forProfile(db, db.profileId).get(reference)!;
    expect(checkpoint.resolve(player.state.videos)!.index, 1);
  });

  test('live mix keeps ten upcoming songs and saves only admitted entries',
      () async {
    final mix = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: 'RDtestseed001',
        profileId: db.profileId);
    Video song(int index) {
      final id = 'mixSong${index.toString().padLeft(4, '0')}';
      return Video(
          videoId: id,
          title: id,
          lengthSeconds: 100,
          musicMetadata: MusicMetadata(title: id, artist: 'Artist'));
    }

    final original = [song(0), song(1)];
    final more = [for (var index = 2; index < 13; index++) song(index)];
    final cursors = <String>[];
    final repeatedPage = Completer<List<Video>>();
    final secondRequest = Completer<void>();
    await player.playPlaylist(original,
        reference: mix,
        fromMusic: true,
        audio: true,
        startIndex: 1, continueMix: (tail, {required isCurrent}) async {
      cursors.add(tail);
      if (cursors.length == 1) {
        return [
          ...original,
          more.first.copyWith(filterHide: true, videoId: song(99).videoId),
          ...more,
          more.last,
        ];
      }
      secondRequest.complete();
      return repeatedPage.future;
    });

    Future<void> hasTenAhead() async {
      if (player.state.playQueue.length != 10) {
        await player.stream
            .firstWhere((snapshot) => snapshot.playQueue.length == 10)
            .timeout(const Duration(seconds: 2));
      }
    }

    await hasTenAhead();
    expect(cursors, [original.last.videoId]);
    expect(player.playlistComplete, isFalse);
    expect(player.state.videos.map((video) => video.videoId),
        [...original, ...more.take(10)].map((video) => video.videoId));
    await PlaybackSessionPersistence.pendingWrites;
    expect(player.savedSession?.playlistComplete, isTrue);
    expect(player.savedSession?.videos.map((video) => video.videoId),
        [...original, ...more.take(10)].map((video) => video.videoId));

    await player.selectQueueOccurrence(player.state.playQueue.first);
    await hasTenAhead();
    expect(cursors, hasLength(1));
    expect(player.state.videos.last.videoId, more.last.videoId);

    await player.selectQueueOccurrence(player.state.playQueue.first);
    await secondRequest.future.timeout(const Duration(seconds: 2));
    expect(cursors, [original.last.videoId, more.last.videoId]);
    final exhausted = Completer<void>();
    void completed() {
      if (player.playlistComplete && !exhausted.isCompleted) {
        exhausted.complete();
      }
    }

    player.playlistLoadingRevision.addListener(completed);
    try {
      repeatedPage.complete([more.last, ...original]);
      await exhausted.future.timeout(const Duration(seconds: 2));
    } finally {
      player.playlistLoadingRevision.removeListener(completed);
    }
    expect(player.playlistComplete, isTrue);
    expect(player.state.playQueue, hasLength(9));
    await player.selectQueueOccurrence(player.state.playQueue.first);
    await Future<void>.delayed(Duration.zero);
    expect(cursors, hasLength(2));
  });

  test('live mix keeps its catalog account after playing on another instance',
      () async {
    const id = 'mixStart001';
    const mixId = 'RD$id';
    const choice = Server(id: 'chosen-instance', url: 'https://chosen.example');
    final origin = await db.getCurrentlySelectedServer();
    await db.upsertServer(choice);
    final requests = <(String, String, String?)>[];
    final client = MockClient((request) async {
      final path = request.url.path;
      final cursor = request.url.queryParameters['continuation'];
      requests.add((request.url.origin, path, cursor));
      final Object body = switch (path) {
        '/api/v1/mixes/$mixId' => {
            'mixId': mixId,
            'title': 'Saved mix',
            'videos': [
              {'videoId': id, 'title': 'Listed mix song', 'isListed': true},
              if (cursor == id)
                for (var index = 0; index < 10; index++)
                  {
                    'videoId': 'mixFollow0$index',
                    'title': 'Next mix song $index',
                  },
            ],
          },
        '/api/v1/videos/$id' => {
            'videoId': id,
            'title': 'Listed mix song',
            'isListed': true,
            'formatStreams': <Object>[],
            'adaptiveFormats': <Object>[],
          },
        _ => <Object>[],
      };
      return http.Response(jsonEncode(body), 200,
          request: request, headers: {'content-type': 'application/json'});
    });
    addTearDown(client.close);
    service = Service(httpClient: client, wait: (_) async {});
    final catalog = InvidiousMusicCatalogService(api: service);
    final mix = await catalog.getPlaylist(mixId);
    await player.playPlaylistOnInstance(
        mix.tracks.map((track) => track.toVideo()).toList(), choice,
        reference: PlaylistReference(
            kind: PlaylistSourceKind.public,
            playlistId: mixId,
            profileId: db.profileId),
        startIndex: 0,
        expectedGeneration: player.playbackInstanceChoiceGeneration,
        audio: true,
        continueMix: mix.continueMix);

    if (player.state.playQueue.length != 10) {
      await player.stream
          .firstWhere((state) => state.playQueue.length == 10)
          .timeout(const Duration(seconds: 2));
    }
    expect(player.state.currentlyPlaying?.videoId, id);
    expect(
        requests.where((entry) =>
            entry.$2 == '/api/v1/mixes/$mixId' ||
            entry.$2 == '/api/v1/videos/$id'),
        [
          (origin.url, '/api/v1/mixes/$mixId', null),
          (choice.url, '/api/v1/videos/$id', null),
          (origin.url, '/api/v1/mixes/$mixId', id),
        ]);
    expect(player.state.videos.skip(1).map((video) => video.watchSource),
        everyElement(WatchVideoAccount.fromServer(origin)));
  });

  test('a late playlist downgrade invalidates current and queued choices',
      () async {
    final origin = await db.getCurrentlySelectedServer();
    const choice = Server(id: 'other', url: 'https://other.example');
    await db.upsertServer(choice);
    final initial = [
      for (final entry in entries.take(2)) entry.copyWith(isListed: true)
    ];
    final loader = _Pages(
        Playlist(
            playlistId: reference.playlistId,
            title: 'Playlist',
            author: '',
            videoCount: 3,
            videos: initial),
        reference);
    addTearDown(loader.controller.close);
    await player.playPlaylist(initial,
        reference: reference, playlistLoader: loader);
    final current = player.state.currentQueueId!;
    final next = player.state.playQueue.single;
    expect(player.canChangePlaybackInstance, isTrue);
    expect(player.canSelectQueuedPlaybackInstance(next), isTrue);
    final generation = player.playbackInstanceChoiceGeneration;

    // The loader's current access policy changes synchronously, before its
    // queued notification reaches the player and updates displayed rows.
    loader.restrictedOrigin = origin;
    await expectLater(
        player.selectPlaybackInstance(choice, expectedGeneration: generation),
        throwsStateError);
    await player.selectQueuedPlaybackInstance(next, choice,
        expectedGeneration: generation);
    await player.playPlaylistOnInstance(initial, choice,
        reference: reference,
        playlistLoader: loader,
        startIndex: 1,
        expectedGeneration: generation);
    expect(metadata.requests, ['a']);
    expect(player.state.currentQueueId, current);

    loader.publish(initial, complete: true);
    await Future<void>.delayed(Duration.zero);
    expect(player.state.videos.map((entry) => entry.watchSource),
        everyElement(WatchVideoAccount.fromServer(origin)));
    await PlaybackSessionPersistence.pendingWrites;
    final session = player.savedSession;
    expect(
        session?.videos
            .where((entry) => playbackQueueId(entry) == current)
            .singleOrNull
            ?.watchSource,
        WatchVideoAccount.fromServer(origin));
  });

  test(
      'Other versions expires immediately when the playlist becomes restricted',
      () async {
    final origin = await db.getCurrentlySelectedServer();
    const song = Video(
        videoId: 'original001',
        title: 'Song',
        isListed: true,
        lengthSeconds: 100,
        musicMetadata: MusicMetadata(title: 'Song', artist: 'Performer'));
    final loader = _Pages(
        Playlist(
            playlistId: reference.playlistId,
            title: 'Playlist',
            author: '',
            videoCount: 1,
            videos: [song]),
        reference);
    addTearDown(loader.controller.close);
    await player.playPlaylist([song],
        reference: reference,
        playlistLoader: loader,
        fromMusic: true,
        audio: true);
    final current = player.state.currentlyPlaying!;
    expect(current.canRoutePublicly, isTrue);
    expect(player.canBrowseMusicPerformances(current), isTrue);

    // A policy change must stop the picker before the displayed row is rebound.
    loader.restrictedOrigin = origin;
    expect(player.canBrowseMusicPerformances(current), isFalse);
    final version = song.copyWith(
        videoId: 'version0001', playbackConnection: BackendPlayback(origin));
    expect(
        await player.playMusicPerformance(current, version,
            occurrenceId: player.state.currentQueueId!),
        isFalse);
    expect(player.state.currentlyPlaying, current);
  });

  for (final audio in [false, true]) {
    test(
        'a confirmed playlist member uses its activity primary and backup '
        '(audio=$audio)', () async {
      const watch = Server(id: 'watch-route', url: 'https://watch.example');
      const music = Server(id: 'music-route', url: 'https://music.example');
      const watchBackup =
          Server(id: 'watch-backup', url: 'https://watch-backup.example');
      const musicBackup =
          Server(id: 'music-backup', url: 'https://music-backup.example');
      for (final account in [watch, music, watchBackup, musicBackup]) {
        await db.upsertServer(account);
      }
      for (final (activity, primary, backup) in [
        (InstanceActivity.video, watch, watchBackup),
        (InstanceActivity.music, music, musicBackup),
      ]) {
        await InstanceActivityPreferences.save(
            db,
            activity,
            InstanceActivityPreference(
                primaryChoice: InstanceActivityPreferences.choiceId(primary),
                backups: [InstanceActivityPreferences.choiceId(backup)]));
      }
      final primary = audio ? music : watch;
      final backup = audio ? musicBackup : watchBackup;
      final source = await db.getCurrentlySelectedServer();
      const firstId = 'recording01';
      const nextId = 'recording02';
      const visibilityFields = 'videoId,isListed,title,paid,premium';
      const musicPlaybackFields =
          'videoId,title,isListed,paid,premium,isUpcoming,premiereTimestamp,'
          'liveNow,lengthSeconds,dashUrl,hlsUrl,formatStreams,adaptiveFormats,'
          'captions,storyboards,author,authorId,authorUrl,videoThumbnails,'
          'isShort,chapters,musicMetadata,authorVerified,genre,viewCount,'
          'published,description,authorThumbnails';
      final requests = <(String, String, String?)>[];
      final client = MockClient((request) async {
        const headers = {'content-type': 'application/json'};
        if (!request.url.path.startsWith('/api/v1/videos/')) {
          return http.Response('[]', 200, headers: headers);
        }
        final id = request.url.pathSegments.last;
        final fields = request.url.queryParameters['fields'];
        requests.add((id, request.url.origin, fields));
        if (id == nextId && request.url.origin == primary.url) {
          return http.Response('{"error":"Unavailable"}', 503,
              headers: headers, request: request);
        }
        return http.Response(
            jsonEncode({
              'videoId': id,
              'title': 'Public recording',
              'isListed': true,
              'lengthSeconds': 100,
              if (!audio && fields != visibilityFields)
                'hlsUrl': '${request.url.origin}/api/manifest/hls/id/$id',
              'formatStreams': <Object>[],
              'adaptiveFormats': <Object>[],
            }),
            200,
            headers: headers,
            request: request);
      });
      addTearDown(client.close);
      service = Service(httpClient: client, wait: (_) async {});
      final rows = [
        for (final (index, id) in [firstId, nextId].indexed)
          WatchVideoSelection.bindProvisionalPlaylistMember(
              Video(
                  videoId: id,
                  index: index,
                  musicMetadata:
                      const MusicMetadata(title: 'Song', artist: 'Artist')),
              source),
      ];
      await player.playPlaylist(rows,
          reference: reference, audio: audio, fromMusic: audio);
      expect(requests, [
        (firstId, source.url, visibilityFields),
        (firstId, primary.url, audio ? musicPlaybackFields : null),
      ]);
      expect(player.state.currentlyPlaying?.musicMetadata?.artist, 'Artist');

      final next = player.stream
          .firstWhere((s) =>
              s.currentlyPlaying?.playbackConnection?.server.url == backup.url)
          .timeout(const Duration(seconds: 3));
      player.playNext();
      final state = await next;
      expect(state.currentlyPlaying?.videoId, nextId);
      expect(requests.where((entry) => entry.$1 == nextId).toSet().toList(), [
        (nextId, source.url, visibilityFields),
        (nextId, primary.url, audio ? musicPlaybackFields : null),
        (nextId, backup.url, audio ? musicPlaybackFields : null),
      ]);
      expect(player.playlistReference, reference);
      expect(
          player.state.videos.map((video) => video.videoId), [firstId, nextId]);
    });
  }

  for (final (primaryBody, backupBody) in [('', '{'), ('{', '')]) {
    test(
        'confirmed Watch playlist recovery skips invalid playback replies '
        '(empty primary=${primaryBody.isEmpty})', () async {
      const watch = Server(id: 'watch-route', url: 'https://watch.example');
      const backup = Server(id: 'watch-backup', url: 'https://backup.example');
      const last = Server(id: 'last-backup', url: 'https://last.example');
      for (final account in [watch, backup, last]) {
        await db.upsertServer(account);
      }
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.video,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(watch),
              backups: [
                InstanceActivityPreferences.choiceId(backup),
                InstanceActivityPreferences.choiceId(last),
              ]));
      final source = await db.getCurrentlySelectedServer();
      const recording = 'recording01';
      const visibilityFields = 'videoId,isListed,title,paid,premium';
      final requests = <(String, String?)>[];
      final client = MockClient((request) async {
        const headers = {'content-type': 'application/json'};
        if (!request.url.path.startsWith('/api/v1/videos/')) {
          return http.Response('[]', 200, headers: headers);
        }
        final fields = request.url.queryParameters['fields'];
        requests.add((request.url.origin, fields));
        final body = switch (request.url.origin) {
          'https://watch.example' => primaryBody,
          'https://backup.example' => backupBody,
          _ => jsonEncode({
              'videoId': recording,
              'title': 'Public recording',
              'isListed': true,
              if (fields != visibilityFields)
                'hlsUrl': '${last.url}/api/manifest/hls/id/$recording',
            }),
        };
        return http.Response(body, 200, headers: headers, request: request);
      });
      addTearDown(client.close);
      service = Service(httpClient: client, wait: (_) async {});
      final entry = WatchVideoSelection.bindProvisionalPlaylistMember(
          const Video(videoId: recording), source);

      await player.playPlaylist([entry], reference: reference, audio: false);

      expect(requests, [
        (source.url, visibilityFields),
        (watch.url, null),
        (backup.url, null),
        (last.url, null),
      ]);
      final admitted = player.state.currentlyPlaying!;
      expect(admitted.videoId, recording);
      expect(admitted.canRoutePublicly, isTrue);
      expect(admitted.playbackConnection?.server.url, last.url);
      expect(admitted.playbackConnection?.isInstanceFallback, isTrue);
      expect(player.playlistReference, reference);
    });
  }

  test('an inconclusive playlist proof leaves playback bound to its origin',
      () async {
    final source = await db.getCurrentlySelectedServer();
    const primary = Server(id: 'video-primary', url: 'https://choice.example');
    await db.upsertServer(primary);
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.video,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(primary)));
    final destinations = <String>[];
    final client = MockClient((request) async {
      const headers = {'content-type': 'application/json'};
      if (!request.url.path.startsWith('/api/v1/videos/')) {
        return http.Response('[]', 200, headers: headers);
      }
      destinations.add(request.url.origin);
      return http.Response(
          '{"videoId":"recording01","title":"Unconfirmed upload",'
          '"lengthSeconds":100,"formatStreams":[],"adaptiveFormats":[]}',
          200,
          headers: headers,
          request: request);
    });
    addTearDown(client.close);
    service = Service(httpClient: client);
    final entry = WatchVideoSelection.bindProvisionalPlaylistMember(
        const Video(videoId: 'recording01'), source);
    await player.playPlaylist([entry], reference: reference, audio: false);
    expect(destinations, [source.url, source.url]);
    expect(player.state.currentlyPlaying?.watchSource, entry.watchSource);
  });

  test('a superseded playlist lookup cannot dispatch promoted playback',
      () async {
    final source = await db.getCurrentlySelectedServer();
    const staleId = 'recording01';
    final arrived = Completer<void>();
    final reply = Completer<void>();
    final destinations = <(String, bool)>[];
    final client = MockClient((request) async {
      const headers = {'content-type': 'application/json'};
      if (!request.url.path.startsWith('/api/v1/videos/')) {
        return http.Response('[]', 200, headers: headers);
      }
      final id = request.url.pathSegments.last;
      final proof = request.url.queryParameters.containsKey('fields');
      destinations.add((id, proof));
      if (id == staleId && proof) {
        arrived.complete();
        await reply.future;
      }
      return http.Response(
          jsonEncode({
            'videoId': id,
            'title': 'Public upload',
            'isListed': true,
            'lengthSeconds': 100,
            'formatStreams': <Object>[],
            'adaptiveFormats': <Object>[],
          }),
          200,
          headers: headers,
          request: request);
    });
    addTearDown(() {
      if (!reply.isCompleted) reply.complete();
      client.close();
    });
    service = Service(httpClient: client);
    final entry = WatchVideoSelection.bindProvisionalPlaylistMember(
        const Video(videoId: staleId), source);
    final opening =
        player.playPlaylist([entry], reference: reference, audio: false);
    await arrived.future.timeout(const Duration(seconds: 3));
    final replacement = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: 'PLreplacement',
        profileId: db.profileId);
    await player.playPlaylist(
        [const Video(videoId: 'recording02', isListed: true)],
        reference: replacement, audio: false);
    reply.complete();
    await opening;
    expect(
        destinations.where((entry) => entry.$1 == staleId), [(staleId, true)]);
    expect(player.playlistReference, replacement);
    expect(player.state.currentlyPlaying?.videoId, 'recording02');
  });

  test('Music playlist Play All and late pages use the saved upload', () async {
    const source = Video(
        videoId: 'original001',
        musicMetadata: MusicMetadata(title: 'Recording', artist: 'Artist'),
        isListed: true,
        index: 0);
    final match = source.copyWith(videoId: 'matched0001');
    await MusicPlaylistVersions(db).remember(reference, source, match,
        playedId: source.videoId, isCurrent: () => true);
    await player.playPlaylist([source], reference: reference, fromMusic: true);
    expect(metadata.musicRequests, contains(match.videoId));
    expect(metadata.musicRequests, isNot(contains(source.videoId)));
    final duplicate =
        assignPlaylistEntryIds([source.copyWith(index: 4, indexId: 'later')])
            .single;
    // The second duplicate arrives independently from the upstream list.
    player.appendPlaylistVideos([source, duplicate],
        reference: reference, generation: player.playlistGeneration);
    expect(player.state.videos.map((v) => v.videoId),
        [match.videoId, match.videoId]);
    expect(player.state.videos.last.queueEntryId, duplicate.queueEntryId);
  });

  for (final restored in [false, true]) {
    test(
        'a temporary instance opens the remembered rendition '
        '(restored=$restored)', () async {
      const original = Video(
          videoId: 'original001',
          musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist'),
          isListed: true);
      const choice =
          Server(id: 'chosen-instance', url: 'https://chosen.example');
      await db.upsertServer(choice);
      final match = original.copyWith(videoId: 'matched0001');
      final rows = assignPlaylistEntryIds([
        original.copyWith(index: 0),
        original.copyWith(index: 1),
      ]);
      await MusicPlaylistVersions(db).remember(reference, original, match,
          playedId: original.videoId, isCurrent: () => true);
      final ids = rows.map(playbackQueueId).toList();
      if (restored) {
        final saved = PlaybackSession(
            videos: [
              for (final row in rows)
                match.copyWith(queueEntryId: row.queueEntryId)
            ],
            currentId: ids[0],
            seconds: 0,
            next: [ids[1]],
            audio: true,
            playlistReference: reference,
            playlistEntries: rows,
            playlistComplete: true);
        await db
            .saveSetting(SettingsValue(playbackSessionSetting, saved.encode()));
        player.restoreSession();
        expect(player.state.isHidden, isTrue);
        expect(player.state.currentlyPlaying, isNull);
        expect(player.playlistReference, reference);
        expect(player.state.videos.map(playbackQueueId), ids);
      }

      final requests = <(String, String)>[];
      final client = MockClient((request) async {
        const headers = {'content-type': 'application/json'};
        if (!request.url.path.startsWith('/api/v1/videos/')) {
          return http.Response('[]', 200, headers: headers);
        }
        final id = request.url.pathSegments.last;
        requests.add((id, request.url.origin));
        return http.Response(
            jsonEncode({
              'videoId': id,
              'title': 'Remembered song',
              'isListed': true,
              'formatStreams': <Object>[],
              'adaptiveFormats': <Object>[],
            }),
            200,
            headers: headers,
            request: request);
      });
      addTearDown(client.close);
      service = Service(httpClient: client, wait: (_) async {});
      await player.playPlaylistOnInstance(rows, choice,
          reference: reference,
          startIndex: 1,
          expectedGeneration: player.playbackInstanceChoiceGeneration,
          audio: true,
          startAt: const Duration(seconds: 11));

      expect(requests, [(match.videoId, choice.url)]);
      expect(player.state.currentQueueId, ids[1]);
      expect(player.state.currentlyPlaying?.videoId, match.videoId);
      expect(player.state.position, const Duration(seconds: 11));
      expect(player.state.videos.map((row) => row.videoId),
          [match.videoId, match.videoId]);
      expect(player.state.videos.map(playbackQueueId), ids);
      expect(player.state.playedVideos, [ids[0]]);
      final command = player.state.mediaCommand!.value as SwitchVideoValue;
      expect(command.video.videoId, match.videoId);
    });
  }

  test('a matched recording resumes at the played duplicate and its time',
      () async {
    const song = Video(
        videoId: 'original001',
        musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist'),
        isListed: true);
    final songs = [
      song.copyWith(indexId: 'first'),
      song.copyWith(indexId: 'second'),
    ];
    final match = song.copyWith(videoId: 'matched0001', lengthSeconds: 100);
    await MusicPlaylistVersions(db).remember(reference, song, match,
        playedId: song.videoId, isCurrent: () => true);
    await player.playPlaylist(songs,
        reference: reference, startIndex: 1, fromMusic: true);
    expect(player.state.currentlyPlaying?.videoId, match.videoId);
    await player.saveProgress(37);
    final progress = PlaylistProgressService.forProfile(db, db.profileId);
    final saved = progress.get(reference);
    expect(saved, isNotNull);
    expect(saved!.videoId, song.videoId);
    expect(saved.resolve(songs)!.index, 1);
    expect(db.getVideoPlaybackProgress(match.videoId).resumePosition(),
        const Duration(seconds: 37));
    final playlist = Playlist(
        playlistId: reference.playlistId,
        title: 'Playlist',
        author: '',
        isListed: true,
        videoCount: songs.length,
        videos: [
          for (final row in songs)
            row.copyWith(musicMetadata: null, genre: 'Music')
        ]);
    final reopened = PlaylistCubit(PlaylistState(playlist: playlist), player);
    addTearDown(reopened.close);
    await reopened.loader.ready;
    await Future<void>.delayed(Duration.zero);
    final resume = reopened.resumeDetails;
    expect(resume.target?.index, 1);
    expect(resume.position, const Duration(seconds: 37));
    final request = await reopened.playbackRequest(resume: true);
    expect(request?.startIndex, 1);
    expect(request?.startAt, const Duration(seconds: 37));
    await progress.removeForVideo(match.videoId);
    expect(progress.get(reference), isNull);
  });

  test('a repeated upload selects its requested occurrence', () async {
    await player.playPlaylist(entries, reference: reference, startIndex: 2);
    expect(metadata.requests, ['a']);
    expect(player.currentIndex, 2);
    expect(player.state.playedVideos, hasLength(2));
    final checkpoint =
        PlaylistProgressService.forProfile(db, db.profileId).get(reference)!;
    expect(checkpoint.resolve(player.state.videos)!.index, 2);
    // Fresh stream metadata does not contain the playlist's source position.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(player.savedSession!.videos[2].index, 2);
  });

  test('explicit resume past the watched threshold keeps precise time',
      () async {
    await player.playPlaylist(entries,
        reference: reference,
        startIndex: 1,
        startAt: const Duration(seconds: 95));
    final progress = db.getVideoPlaybackProgress('b');
    expect(progress.progress, 1);
    expect(progress.positionSeconds, 95);
    expect(progress.durationSeconds, 100);
    expect(progress.resumePosition(), const Duration(seconds: 95));
    expect(player.state.position, const Duration(seconds: 95));
    expect((player.state.mediaCommand!.value as SwitchVideoValue).startAt,
        const Duration(seconds: 95));
    final checkpoint =
        PlaylistProgressService.forProfile(db, db.profileId).get(reference)!;
    expect(checkpoint.completed, isFalse);
    expect(checkpoint.resolve(player.state.videos)!.index, 1);
  });

  test('playlist resume retains audio mode after another video plays',
      () async {
    await player.playPlaylist(entries,
        reference: reference, startIndex: 1, audio: true);
    await player.saveProgress(4);
    player.pause();
    await player.playVideo([entries.last], audio: false);
    final checkpoint =
        PlaylistProgressService.forProfile(db, db.profileId).get(reference)!;
    expect(checkpoint.audio, isTrue);
    final target = checkpoint.resolve(entries)!;
    await player.playPlaylist(entries,
        reference: reference,
        startIndex: target.index,
        startAt:
            db.getVideoPlaybackProgress(target.video.videoId).resumePosition(),
        audio: checkpoint.audio);
    expect(player.state.isAudio, isTrue);
    expect(player.state.position, const Duration(seconds: 4));
  });

  test('explicit Music playlist resume works with automatic restore disabled',
      () async {
    await settings.setMusicRememberQueueAfterRestart(false);
    final songs = [
      for (final video in entries)
        video.copyWith(
            musicMetadata: MusicMetadata(title: video.videoId, artist: 'Band')),
    ];
    await player.playPlaylist(songs,
        reference: reference, startIndex: 2, fromMusic: true);
    await player.saveProgress(9);
    player.pause();
    await player.close();

    player = TestPlayerCubit(PlayerState.init(null), settings);
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(player);
    player.restoreSession();
    expect(player.savedSession, isNull);
    final checkpoint =
        PlaylistProgressService.forProfile(db, db.profileId).get(reference)!;
    final target = checkpoint.resolve(songs)!;
    expect(target.index, 2);
    await player.playPlaylist(songs,
        reference: reference,
        startIndex: target.index,
        startAt:
            db.getVideoPlaybackProgress(target.video.videoId).resumePosition(),
        audio: checkpoint.audio,
        fromMusic: true);
    expect(player.state.isAudio, isTrue);
    expect(player.state.position, const Duration(seconds: 9));
  });

  for (final replaceWithPlaylist in [true, false]) {
    test(
        'pending ${replaceWithPlaylist ? 'playlist' : 'video'} replacement keeps a coherent saved session',
        () async {
      await player.playPlaylist(entries,
          reference: reference, startIndex: 1, audio: true);
      await player.onProgress(const Duration(seconds: 37));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      metadata.heldVideoId = 'replacement';
      metadata.heldMetadata = Completer<Video>();
      metadata.heldRequested = Completer<void>();
      final replacementReference = PlaylistReference(
          kind: PlaylistSourceKind.public,
          playlistId: 'PLreplacement',
          profileId: db.profileId);
      const replacement = [Video(videoId: 'replacement', index: 0)];
      final pending = replaceWithPlaylist
          ? player.playPlaylist(replacement,
              reference: replacementReference, audio: false)
          : player.playVideo(replacement, audio: false);
      await metadata.heldRequested!.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final saved = player.savedSession!;
      expect(saved.playlistReference, reference);
      expect(saved.currentId, playbackQueueId(player.state.currentlyPlaying!));
      expect(saved.videos.map((video) => video.videoId), ['a', 'b', 'a', 'c']);
      expect(saved.audio, isTrue);
      expect(saved.seconds, 37);

      metadata.heldMetadata!.complete(const Video(
          videoId: 'replacement',
          lengthSeconds: 100,
          formatStreams: [],
          adaptiveFormats: []));
      await pending;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final replaced = player.savedSession!;
      expect(replaced.playlistReference,
          replaceWithPlaylist ? replacementReference : null);
      expect(replaced.videos.single.videoId, 'replacement');
      expect(replaced.currentId, playbackQueueId(replaced.videos.single));
      expect(replaced.audio, isFalse);
      expect(replaced.seconds, 0);
    });
  }

  test('stopping a pending replacement retains the previous coherent session',
      () async {
    await player.playPlaylist(entries,
        reference: reference, startIndex: 1, audio: true);
    await player.onProgress(const Duration(seconds: 37));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final before = player.savedSession!.encode();
    metadata.heldVideoId = 'replacement';
    metadata.heldMetadata = Completer<Video>();
    metadata.heldRequested = Completer<void>();
    final pending =
        player.playVideo([const Video(videoId: 'replacement')], audio: false);
    await metadata.heldRequested!.future.timeout(const Duration(seconds: 2));
    player.hide();
    metadata.heldMetadata!.complete(const Video(
        videoId: 'replacement',
        lengthSeconds: 100,
        formatStreams: [],
        adaptiveFormats: []));
    await pending;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(player.savedSession!.encode(), before);
  });

  test(
      'progress during replacement does not write the incoming playlist cursor',
      () async {
    await player.playPlaylist(entries,
        reference: reference, startIndex: 1, audio: true);
    metadata.heldVideoId = 'b';
    metadata.heldMetadata = Completer<Video>();
    metadata.heldRequested = Completer<void>();
    final replacementReference = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: 'PLreplacement',
        profileId: db.profileId);
    final pending = player.playPlaylist(entries,
        reference: replacementReference, startIndex: 1, audio: false);
    await metadata.heldRequested!.future.timeout(const Duration(seconds: 2));
    await player.saveProgress(42);
    final checkpoints = PlaylistProgressService.forProfile(db, db.profileId);
    expect(checkpoints.get(replacementReference), isNull);
    expect(checkpoints.get(reference)!.audio, isTrue);
    metadata.heldMetadata!.complete(const Video(
        videoId: 'b',
        lengthSeconds: 100,
        formatStreams: [],
        adaptiveFormats: []));
    await pending;
    expect(checkpoints.get(replacementReference)!.audio, isFalse);
  });

  for (final version in [1, 2]) {
    test(
        'an ordinary version $version restored queue repeats after its last item',
        () async {
      final data = jsonDecode(PlaybackSession(
          videos: entries.take(2).toList(),
          currentId: 'b',
          seconds: 37,
          played: const ['a']).encode()) as Map<String, dynamic>;
      data['version'] = version;
      await db
          .saveSetting(SettingsValue(playbackSessionSetting, jsonEncode(data)));
      await settings.setRepeatMode(PlayerRepeat.repeatAll);
      await player.resumeSession();
      expect(player.playlistReference, isNull);
      expect(player.playlistComplete, isTrue);
      final next = player.stream
          .firstWhere((state) => state.currentlyPlaying?.videoId == 'a');
      player.playNext();
      await next.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(player.state.playQueue.toList(), ['b']);
      expect(metadata.requests, ['b', 'a']);
    });
  }

  test('a paused mode toggle updates the playlist resume choice', () async {
    await player.playPlaylist(entries,
        reference: reference, startIndex: 1, audio: false);
    player.pause();
    final checkpoints = PlaylistProgressService.forProfile(db, db.profileId);
    expect(checkpoints.get(reference)!.audio, isFalse);
    final changed = Completer<void>();
    void updated() {
      if (checkpoints.get(reference)?.audio == true && !changed.isCompleted) {
        changed.complete();
      }
    }

    checkpoints.changes.addListener(updated);
    try {
      player.switchAudio(true);
      await changed.future.timeout(const Duration(seconds: 2));
    } finally {
      checkpoints.changes.removeListener(updated);
    }
    expect(checkpoints.get(reference)!.audio, isTrue);
  });

  test('late playback progress cannot recreate cleared playlist history',
      () async {
    await player.playPlaylist(entries, reference: reference, startIndex: 1);
    await player.saveProgress(40);
    final checkpoints = PlaylistProgressService.forProfile(db, db.profileId);
    expect(checkpoints.get(reference), isNotNull);
    await db.clearLocalHistory();
    await player.saveProgress(50);
    expect(checkpoints.get(reference), isNull);
    expect(db.getVideoPlaybackProgress('b').positionSeconds, isNull);
    await player.playPlaylist(entries, reference: reference, startIndex: 2);
    expect(checkpoints.get(reference)!.resolve(player.state.videos)!.index, 2);
  });

  test('filtering cannot shift the selected item to its neighbour', () async {
    final filtered = [entries[0].copyWith(filtered: true), ...entries.skip(1)];
    await player.playPlaylist(filtered, reference: reference, startIndex: 1);
    expect(metadata.requests, ['b']);
    expect(player.currentIndex, 0);
    await expectLater(
        player.playPlaylist(filtered, reference: reference, startIndex: 0),
        throwsStateError);
    expect(metadata.requests, ['b']);
  });

  test('whole playlist shuffle retains playable occurrences and source order',
      () async {
    final source = [
      const Video(videoId: 'filtered', filtered: true),
      for (final entry in entries)
        entry.copyWith(
            musicMetadata: MusicMetadata(title: entry.videoId, artist: 'Band')),
      const Video(videoId: 'hidden', filterHide: true),
      const Video(videoId: 'upcoming', isUpcoming: true),
    ];
    final assigned = assignPlaylistEntryIds(source);
    final eligible = assigned.skip(1).take(entries.length);

    await player.playPlaylist(source,
        reference: reference, fromMusic: true, audio: true, shuffleOnce: true);

    final state = player.state;
    final current = state.currentQueueId!;
    final traversal = [current, ...state.playQueue];
    expect(traversal, unorderedEquals(eligible.map(playbackQueueId)));
    expect(state.videos.map(playbackQueueId), traversal);
    expect(state.videos.where((entry) => entry.videoId == 'a'), hasLength(2));
    expect(state.playedVideos, isEmpty);
    expect(settings.state.playerShuffleMode, isFalse);
    expect(player.playlistReference, reference);

    await player.saveProgress(4);
    final checkpoint =
        PlaylistProgressService.forProfile(db, db.profileId).get(reference)!;
    final sourceIndex =
        assigned.indexWhere((entry) => playbackQueueId(entry) == current);
    expect(checkpoint.entryId, current);
    expect(checkpoint.indexHint, sourceIndex);
    expect(checkpoint.resolve(source)!.index, sourceIndex);
  });

  test('an invalid index or another profile leaves the queue untouched',
      () async {
    await player.playVideo([entries[0]]);
    final before = player.state;
    await expectLater(
        player.playPlaylist(entries,
            reference: reference, startIndex: entries.length),
        throwsRangeError);
    await expectLater(
        player.playPlaylist(entries,
            reference: PlaylistReference(
                kind: PlaylistSourceKind.public,
                playlistId: 'PLtest',
                profileId: 'another')),
        throwsStateError);
    expect(player.state, before);
  });

  test('late pages cannot replace a newer playback request', () async {
    final ordered = assignPlaylistEntryIds(entries);
    await player.playPlaylist(ordered.take(2).toList(), reference: reference);
    final generation = player.playlistGeneration;
    await player.playVideo([entries.last]);
    expect(
        player.appendPlaylistVideos(ordered,
            reference: reference, generation: generation),
        isFalse);
    expect(player.state.videos.map((video) => video.videoId), ['c']);
    expect(player.playlistReference, isNull);
  });

  test('page retries preserve manual edits and never restore removed entries',
      () async {
    final ordered = assignPlaylistEntryIds(entries);
    await player.playPlaylist(ordered.take(3).toList(), reference: reference);
    final removedId = playbackQueueId(player.state.videos[1]);
    player.removeVideoFromQueue(removedId);
    player.queueVideos([const Video(videoId: 'manual')]);
    final previousQueue = player.state.playQueue.toList();
    expect(
        player.appendPlaylistVideos(ordered,
            reference: reference, generation: player.playlistGeneration),
        isTrue);
    expect(
        player.state.videos.any((video) => playbackQueueId(video) == removedId),
        isFalse);
    expect(player.state.playQueue.toList(),
        [...previousQueue, playbackQueueId(ordered.last)]);
    expect(
        player.appendPlaylistVideos(ordered,
            reference: reference, generation: player.playlistGeneration),
        isTrue);
    expect(player.state.playQueue.toList(),
        [...previousQueue, playbackQueueId(ordered.last)]);
  });

  test('known rows count toward shifted duplicate occurrence matching',
      () async {
    const first = Video(videoId: 'repeat', indexId: 'first', title: 'Original');
    final initial = assignPlaylistEntryIds([
      first,
      const Video(videoId: 'repeat', index: 1),
    ]);
    await player.playPlaylist(initial, reference: reference);
    player.removeVideoFromQueue(playbackQueueId(initial[1]));
    final retained = player.state.videos.single;
    // The refreshed page gives the removed second occurrence a stable ID.
    final refreshed = assignPlaylistEntryIds([
      first.copyWith(title: 'Updated'),
      first.copyWith(indexId: 'formerly-unindexed'),
      first.copyWith(indexId: 'new'),
    ]);
    for (var attempt = 0; attempt < 2; attempt++) {
      expect(
          player.appendPlaylistVideos(refreshed,
              reference: reference, generation: player.playlistGeneration),
          isTrue);
      expect(player.state.videos.first, same(retained));
      expect(player.state.videos.map(playbackQueueId),
          [playbackQueueId(initial.first), playbackQueueId(refreshed.last)]);
      expect(
          player.state.playQueue.toList(), [playbackQueueId(refreshed.last)]);
    }
  });

  test('restored paging preserves removals and manually queued entries',
      () async {
    final ordered = assignPlaylistEntryIds(entries);
    final pages = _Pages(
        Playlist(
            title: 'Test',
            playlistId: reference.playlistId,
            author: '',
            videoCount: 4,
            videos: ordered.take(2).toList()),
        reference);
    addTearDown(pages.controller.close);
    await player.playPlaylist(ordered.take(2).toList(),
        reference: reference, playlistLoader: pages);
    player.removeVideoFromQueue(playbackQueueId(ordered[1]));
    player.queueVideos([const Video(videoId: 'manual')]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(player.savedSession!.playlistEntries.map(playbackQueueId),
        ordered.take(2).map(playbackQueueId));
    metadata.playlistPages[1] = Playlist(
        title: 'Test',
        playlistId: reference.playlistId,
        author: '',
        videoCount: 4,
        videos: ordered.take(2).toList());
    metadata.playlistPages[2] =
        metadata.playlistPages[1]!.copyWith(videos: ordered.skip(2).toList());
    player.restoreSession();
    expect(player.playlistReference, reference);
    expect(player.state.hasVideo, isFalse);
    expect(metadata.playlistRequests, isEmpty);
    await player.resumeSession();
    if (!player.playlistComplete) {
      final complete = Completer<void>();
      void changed() {
        if (player.playlistComplete && !complete.isCompleted) {
          complete.complete();
        }
      }

      player.playlistLoadingRevision.addListener(changed);
      try {
        await complete.future.timeout(const Duration(seconds: 2));
      } finally {
        player.playlistLoadingRevision.removeListener(changed);
      }
    }
    expect(metadata.playlistRequests, [1, 2]);
    expect(player.state.videos.map((video) => video.videoId),
        ['a', 'manual', 'a', 'c']);
    expect(player.state.playQueue.toList(),
        ['manual', playbackQueueId(ordered[2]), playbackQueueId(ordered[3])]);
  });

  test('restoring an edited public source does not duplicate shifted indices',
      () async {
    final pages = _Pages(
        Playlist(
            title: 'Test',
            playlistId: reference.playlistId,
            author: '',
            videoCount: 5,
            videos: entries),
        reference);
    addTearDown(pages.controller.close);
    await player.playPlaylist(entries,
        reference: reference, playlistLoader: pages);
    player.removeVideoFromQueue(playbackQueueId(player.state.videos[1]));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final changed = assignPlaylistEntryIds(const [
      Video(videoId: 'c', index: 0),
      Video(videoId: 'a', index: 1),
      Video(videoId: 'new', index: 2),
      Video(videoId: 'a', index: 3),
      Video(videoId: 'b', index: 4),
    ]);
    metadata.playlistPages[1] = Playlist(
        title: 'Changed',
        playlistId: reference.playlistId,
        author: '',
        videoCount: 5,
        videos: changed);
    player.restoreSession();
    final appended = player.stream.firstWhere(
        (state) => state.videos.any((video) => video.videoId == 'new'));
    await player.resumeSession();
    await appended.timeout(const Duration(seconds: 2));
    expect(player.state.videos.map((video) => video.videoId),
        ['a', 'a', 'c', 'new']);
    expect(player.state.playQueue, hasLength(3));
  });

  test('a complete restored source keeps its snapshot without refetching pages',
      () async {
    await player.playPlaylist(entries, reference: reference, startIndex: 2);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(player.savedSession!.playlistComplete, isTrue);
    player.restoreSession();
    await player.resumeSession();
    expect(player.playlistReference, reference);
    expect(player.playlistComplete, isTrue);
    expect(player.currentIndex, 2);
    expect(metadata.playlistRequests, isEmpty);
  });

  test('cold resume keeps the exact local duplicate and playback position',
      () async {
    const playlist = Playlist(
        title: 'Local duplicates',
        playlistId: 'local:duplicates',
        author: '',
        videoCount: 2,
        videos: [
          Video(videoId: 'a', lengthSeconds: 100),
          Video(videoId: 'a', lengthSeconds: 100),
        ]);
    await db.saveSetting(
        SettingsValue(localPlaylistsSetting, jsonEncode([playlist.toJson()])));
    final stored = metadata
        .getLocalPlaylists(database: db)
        .singleWhere((entry) => entry.playlistId == playlist.playlistId);
    final local = PlaylistReference.forPlaylist(stored, db);
    final ordered = assignPlaylistEntryIds(stored.videos);
    final selected = ordered.last;
    expect(selected.indexId, isNotNull);
    expect(selected.indexId, isNot(ordered.first.indexId));

    await player.playPlaylist(ordered,
        reference: local, startIndex: 1, audio: true);
    await player.onProgress(const Duration(seconds: 37));
    await player.close();

    player = TestPlayerCubit(PlayerState.init(null), settings);
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(player);
    expect(player.savedSession!.currentId, playbackQueueId(selected));
    expect(player.savedSession!.seconds, 37);

    await player.resumeSession();

    expect(player.state.currentQueueId, playbackQueueId(selected));
    expect(player.state.startAt, const Duration(seconds: 37));
    expect(player.currentLocalPlaylistEntry?.indexId, selected.indexId);
    expect(player.state.playedVideos, [playbackQueueId(ordered.first)]);
  });

  test('manually queued videos do not replace the source playlist cursor',
      () async {
    await player.playPlaylist(entries, reference: reference, startIndex: 1);
    player.queueVideos([const Video(videoId: 'manual')]);
    await player.skipToVideo(player.state.videos.length - 1);
    await player.saveProgress(42);
    final checkpoint =
        PlaylistProgressService.forProfile(db, db.profileId).get(reference)!;
    expect(checkpoint.videoId, 'b');
    expect(checkpoint.resolve(player.state.videos)!.index, 1);
  });

  test('manual queue order and Play Next preserve source occurrence progress',
      () async {
    final ordered = assignPlaylistEntryIds(entries);
    await player.playPlaylist(ordered, reference: reference, startIndex: 2);
    player.onQueueReorder(2, 0);
    await player.skipToVideo(0);
    await player.saveProgress(30);
    final checkpoints = PlaylistProgressService.forProfile(db, db.profileId);
    expect(checkpoints.get(reference)!.occurrence, 1);
    expect(checkpoints.get(reference)!.resolve(ordered)!.index, 2);
    player.playVideoNext(const Video(videoId: 'manual-next'));
    final next = player.stream.firstWhere(
        (state) => state.currentlyPlaying?.videoId == 'manual-next');
    player.playNext();
    await next.timeout(const Duration(seconds: 2));
    await player.saveProgress(42);
    expect(checkpoints.get(reference)!.occurrence, 1);
    expect(checkpoints.get(reference)!.resolve(ordered)!.index, 2);
  });

  test('Previous keeps pages that arrive while metadata is loading', () async {
    final ordered =
        assignPlaylistEntryIds([entries[0], entries[1], entries[3]]);
    await player.playPlaylist(ordered.take(2).toList(),
        reference: reference, startIndex: 1);
    metadata.heldVideoId = 'a';
    metadata.heldMetadata = Completer<Video>();
    metadata.heldRequested = Completer<void>();
    player.playPrevious();
    await metadata.heldRequested!.future.timeout(const Duration(seconds: 2));
    player.appendPlaylistVideos(ordered,
        reference: reference, generation: player.playlistGeneration);
    final previous = player.stream
        .firstWhere((state) => state.currentlyPlaying?.videoId == 'a');
    metadata.heldMetadata!.complete(const Video(
        videoId: 'a',
        lengthSeconds: 100,
        formatStreams: [],
        adaptiveFormats: []));
    await previous.timeout(const Duration(seconds: 2));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
        player.state.playQueue.toList(), ordered.skip(1).map(playbackQueueId));
  });

  test('native completion saves the source before advancing to a manual item',
      () async {
    await player.playPlaylist(entries, reference: reference, startIndex: 1);
    player.playVideoNext(const Video(videoId: 'manual-next'));
    final next = player.stream.firstWhere(
        (state) => state.currentlyPlaying?.videoId == 'manual-next');
    player.setEvent(const MediaEvent(state: MediaState.completed));
    await next.timeout(const Duration(seconds: 2));
    final checkpoint =
        PlaylistProgressService.forProfile(db, db.profileId).get(reference)!;
    expect(checkpoint.videoId, 'b');
    expect(checkpoint.completed, isTrue);
    expect(checkpoint.resolve(entries)!.index, 2);
    expect(db.getVideoPlaybackProgress('b').positionSeconds, 100);
    await Future<void>.delayed(const Duration(milliseconds: 20));
  });

  test('pending completion cannot advance a newer playback request', () async {
    await player.playPlaylist(entries, reference: reference, startIndex: 1);
    player.playVideoNext(const Video(videoId: 'manual-next'));
    player.setEvent(const MediaEvent(state: MediaState.completed));
    await player.playVideo([const Video(videoId: 'replacement')]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(player.state.currentlyPlaying?.videoId, 'replacement');
    expect(metadata.requests, ['b', 'replacement']);
  });

  test('profile switching releases the loader and refuses late pages',
      () async {
    final ordered = assignPlaylistEntryIds(entries);
    final pages = _Pages(
        Playlist(
            title: 'Test',
            playlistId: reference.playlistId,
            author: '',
            videoCount: 4,
            videos: ordered.take(1).toList()),
        reference);
    addTearDown(pages.controller.close);
    await player.playPlaylist(pages.videos,
        reference: reference, playlistLoader: pages);
    final generation = player.playlistGeneration;
    await player.prepareForProfileSwitch();
    expect(pages.owners, 0);
    pages.publish(ordered, complete: true);
    await Future<void>.delayed(Duration.zero);
    expect(player.state.videos, isEmpty);
    expect(player.playlistReference, isNull);
    expect(
        player.appendPlaylistVideos(ordered,
            reference: reference, generation: generation),
        isFalse);
  });

  test('Music keeps foreground playback across both mixed queue boundaries',
      () async {
    await settings.setSongTransitionMode(SongTransitionMode.pause);
    await settings.setSongTransitionSeconds(5);
    await player.close();
    player = _MediaSessionPlayer(PlayerState.init(null), settings);
    player.audioSession = await AudioSession.instance;
    final handler = app_main.mediaHandler = MediaHandler(player);
    const song = Video(
        videoId: 'song',
        lengthSeconds: 100,
        adaptiveFormats: [],
        formatStreams: [],
        musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist'));
    const untagged = Video(
        videoId: 'manual', queueEntryId: 'ordinary-copy', lengthSeconds: 100);
    const last = Video(
        videoId: 'last',
        queueEntryId: 'music-copy',
        lengthSeconds: 100,
        musicMetadata: MusicMetadata(title: 'Last', artist: 'Artist'));
    await player.playVideo([song], audio: true, fromMusic: true);
    player.queueVideos([untagged, last]);
    player.setEvent(
        const MediaEvent(state: MediaState.playing, type: MediaEventType.play));
    expect(handler.playbackState.value.playing, isTrue);
    expect(player.state.playQueue, ['ordinary-copy', 'music-copy']);

    for (final target in [untagged, last]) {
      final targetId = playbackQueueId(target);
      expect(player.automaticMusicSuccessor, isNull);
      metadata.heldVideoId = target.videoId;
      metadata.heldMetadata = Completer<Video>();
      metadata.heldRequested = Completer<void>();
      final next =
          player.stream.firstWhere((s) => s.currentQueueId == targetId);
      player.setEvent(const MediaEvent(state: MediaState.completed));
      await metadata.heldRequested!.future.timeout(const Duration(seconds: 2));
      // A duplicate completion while metadata is pending belongs to the
      // old item. It must not consume another queue occurrence.
      player.setEvent(const MediaEvent(state: MediaState.completed));
      final duringLoad = handler.playbackState.value;
      final fadesIn = player.isAutomaticMusicHandoffTo(targetId);
      metadata.heldMetadata!
          .complete(target.copyWith(adaptiveFormats: [], formatStreams: []));
      await next.timeout(const Duration(seconds: 2));

      expect(player.state.isAudio, isTrue);
      expect(fadesIn, isFalse);
      expect(player.isAutomaticMusicHandoffTo(targetId), isFalse);
      expect(duringLoad.processingState, AudioProcessingState.buffering,
          reason: 'While loading ${target.videoId}');
      expect(duringLoad.playing, isTrue,
          reason: 'While loading ${target.videoId}');
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      expect(handler.playbackState.value.processingState,
          AudioProcessingState.ready);
      expect(handler.playbackState.value.playing, isTrue);
    }
    expect(metadata.requests, ['manual']);
    expect(metadata.musicRequests, ['last']);
    expect(player.state.playedVideos, ['song', 'ordinary-copy']);
    expect(player.state.playQueue, isEmpty);
  });

  group('Watch playlist Listen', () {
    late _AlternateCatalog alternates;

    Future<PlaylistCubit> openPlaylist(String genre) async {
      final playlist = Playlist(
          playlistId: reference.playlistId,
          title: 'Playlist',
          author: 'Owner',
          videoCount: 2,
          isListed: true,
          videos: [
            for (final (index, id) in ['missing0001', 'working0001'].indexed)
              Video(
                  videoId: id,
                  index: index,
                  title: 'Title $index',
                  author: 'Recording artist',
                  genre: genre,
                  lengthSeconds: 100,
                  isListed: true),
          ]);
      final cubit = PlaylistCubit(PlaylistState(playlist: playlist), player);
      addTearDown(cubit.close);
      await cubit.loader.ready;
      await Future<void>.delayed(Duration.zero);
      return cubit;
    }

    setUp(() async {
      final previous = musicCatalogService;
      musicCatalogService = alternates = _AlternateCatalog();
      addTearDown(() => musicCatalogService = previous);
      await settings.setRepeatMode(PlayerRepeat.repeatOne);
      metadata.unavailableAttempts['missing0001'] = 1;
    });

    test('advances a confirmed missing song while preserving the playlist',
        () async {
      final cubit = await openPlaylist('Music');
      final occurrences = cubit.loader.videos.map(playbackQueueId).toList();
      expect(cubit.loader.videos.first.musicMetadata, isNull);
      await cubit.play(true);
      if (player.state.currentQueueId != occurrences.last) {
        await player.stream
            .firstWhere((state) => state.currentQueueId == occurrences.last)
            .timeout(const Duration(seconds: 2));
      }
      expect(player.state.isAudio, isTrue);
      expect(player.state.videos.map(playbackQueueId), occurrences);
      expect(
          player.isMusicQueueOccurrenceUnavailable(occurrences.first), isTrue);
      expect(alternates.requests, ['missing0001']);
      expect(metadata.musicRequests, ['missing0001', 'working0001']);
    });

    for (final action in [
      'individual Listen',
      'Watch Play',
      'podcast Listen'
    ]) {
      test('$action keeps the failed selection available for Retry', () async {
        final cubit = await openPlaylist(
            action == 'podcast Listen' ? 'Education' : 'Music');
        final first = cubit.loader.videos.first;
        switch (action) {
          case 'individual Listen':
            await cubit.playEntry(first, audio: true);
          case 'Watch Play':
            await cubit.play(null);
          case 'podcast Listen':
            await cubit.play(true);
        }
        expect(player.state.currentQueueId, playbackQueueId(first));
        expect(player.state.mediaEvent.state, MediaState.error);
        expect(player.state.playQueue,
            [playbackQueueId(cubit.loader.videos.last)]);
        expect(
            [...metadata.requests, ...metadata.musicRequests], ['missing0001']);
        if (action != 'individual Listen') {
          expect(alternates.requests, isEmpty);
          expect(player.state.currentlyPlaying?.musicMetadata, isNull);
        }
      });
    }
  });

  group('unavailable songs in a Music playlist', () {
    late _AlternateCatalog alternates;
    List<Video> songs(List<String> ids) => assignPlaylistEntryIds([
          for (final (index, id) in ids.indexed)
            Video(
                videoId: id,
                title: id,
                isListed: true,
                index: index,
                musicMetadata: MusicMetadata(title: id, artist: 'Artist')),
        ]);

    Future<void> until(bool Function(PlayerState) matches) async {
      if (!matches(player.state)) {
        await player.stream
            .firstWhere(matches)
            .timeout(const Duration(seconds: 2));
      }
    }

    setUp(() {
      final previous = musicCatalogService;
      musicCatalogService = alternates = _AlternateCatalog();
      addTearDown(() => musicCatalogService = previous);
    });

    test(
        'Play all can reach a good row after five missing songs with repeat one',
        () async {
      await settings.setRepeatMode(PlayerRepeat.repeatOne);
      final rows = songs([
        for (var i = 1; i <= 5; i++) 'missing0000$i',
        'playable001',
      ]);
      for (final row in rows.take(5)) {
        metadata.unavailableAttempts[row.videoId] = 1;
      }
      await player.playPlaylist(rows,
          reference: reference, fromMusic: true, audio: true);
      await until(
          (state) => state.currentQueueId == playbackQueueId(rows.last));
      expect(metadata.musicRequests, rows.map((row) => row.videoId));
      expect(alternates.requests, rows.take(5).map((row) => row.videoId));
      expect(
          player.state.videos.map(playbackQueueId), rows.map(playbackQueueId));
      expect(settings.state.playerRepeatMode, PlayerRepeat.repeatOne);
    });

    test('repeat all tries each unavailable occurrence once and leaves Retry',
        () async {
      await settings.setRepeatMode(PlayerRepeat.repeatAll);
      final rows = songs(['a', 'b', 'a']);
      metadata.unavailableAttempts.addAll({'a': 2, 'b': 1});
      await player.playPlaylist(rows,
          reference: reference, fromMusic: true, audio: true);
      final last = playbackQueueId(rows.last);
      await until((state) =>
          state.currentQueueId == last &&
          state.mediaEvent.state == MediaState.error);
      expect(metadata.musicRequests, ['a', 'b', 'a']);
      expect(player.state.isPlaying, isFalse);
      expect(
          player.state.videos.map(playbackQueueId), rows.map(playbackQueueId));
      expect(
          rows.every((row) =>
              player.isMusicQueueOccurrenceUnavailable(playbackQueueId(row))),
          isTrue);
    });

    test('skip mode advances immediately without searching for a replacement',
        () async {
      await settings
          .setMusicUnavailableSongAction(MusicUnavailableSongAction.skip);
      final rows = songs(['a', 'good']);
      metadata.unavailableAttempts['a'] = 1;
      await player.playPlaylist(rows,
          reference: reference, fromMusic: true, audio: true);
      await until(
          (state) => state.currentQueueId == playbackQueueId(rows.last));
      expect(metadata.musicRequests, ['a', 'good']);
      expect(alternates.requests, isEmpty);
    });

    test('the default plays a matched upload in the original playlist slot',
        () async {
      final rows = songs(['original001', 'playable001']);
      metadata.unavailableAttempts[rows.first.videoId] = 1;
      alternates.result = MusicAlternateUploadResult(
          MusicAlternateUploadStatus.ready,
          automatic: Video(
              videoId: 'alternate01',
              lengthSeconds: 100,
              adaptiveFormats: const [],
              playbackConnection:
                  BackendPlayback(await db.getCurrentlySelectedServer())));
      await player.playPlaylist(rows,
          reference: reference, fromMusic: true, audio: true);
      expect(alternates.requests, [rows.first.videoId]);
      expect(player.state.currentQueueId, playbackQueueId(rows.first));
      final selected = player.state.currentlyPlaying!;
      expect((selected.playbackSourceId as MusicAlternateUpload).upload.videoId,
          'alternate01');
      expect(player.state.playQueue, [playbackQueueId(rows.last)]);
      expect(metadata.musicRequests, [rows.first.videoId]);
    });

    test('an old playlist failure cannot skip the same selection in a new one',
        () async {
      final rows = songs(['a', 'old-next']);
      metadata.heldVideoId = 'a';
      final held = metadata.heldMetadata = Completer<Video>();
      metadata.heldRequested = Completer<void>();
      final opening = player.playPlaylist(rows,
          reference: reference, fromMusic: true, audio: true);
      await metadata.heldRequested!.future.timeout(const Duration(seconds: 2));
      final next = songs(['a', 'new-next']);
      next[0] = next.first.copyWith(formatStreams: [], adaptiveFormats: []);
      final replacement = PlaylistReference(
          kind: PlaylistSourceKind.public,
          playlistId: 'PLreplacement',
          profileId: db.profileId);
      await player.playPlaylist(next,
          reference: replacement, fromMusic: true, audio: true);
      held.completeError(InvidiousServiceError('Video unavailable',
          statusCode: 404, errorCode: 'Video unavailable'));
      await opening;
      expect(player.playlistReference, replacement);
      expect(player.state.currentQueueId, playbackQueueId(next.first));
      expect(player.state.playQueue, [playbackQueueId(next.last)]);
      expect(metadata.musicRequests, ['a']);
      expect(
          player.isMusicQueueOccurrenceUnavailable(playbackQueueId(next.first)),
          isFalse);
    });

    for (final pauseWhileWaiting in [false, true]) {
      test(
          'a missing last loaded row waits for another page (pause=$pauseWhileWaiting)',
          () async {
        final rows = songs(['missing', 'good']);
        final pages = _Pages(
            Playlist(
                title: 'Paged songs',
                playlistId: reference.playlistId,
                author: '',
                videoCount: rows.length,
                videos: [rows.first]),
            reference);
        addTearDown(pages.controller.close);
        metadata.unavailableAttempts['missing'] = 1;
        await player.playPlaylist(pages.videos,
            reference: reference,
            playlistLoader: pages,
            fromMusic: true,
            audio: true);
        expect(metadata.musicRequests, ['missing']);
        if (pauseWhileWaiting) player.pause();
        pages.publish(rows, complete: true);
        if (pauseWhileWaiting) {
          await until((state) => state.videos.length == 2);
          await Future<void>.delayed(Duration.zero);
          expect(player.state.currentQueueId, playbackQueueId(rows.first));
          expect(player.state.playQueue, [playbackQueueId(rows.last)]);
          expect(metadata.musicRequests, ['missing']);
          expect(player.intendsPlayback, isFalse);
        } else {
          await until(
              (state) => state.currentQueueId == playbackQueueId(rows.last));
          expect(metadata.musicRequests, ['missing', 'good']);
        }
      });
    }

    test('media stays active when the successor arrives after a missing row',
        () async {
      await player.close();
      player = _MediaSessionPlayer(PlayerState.init(null), settings);
      player.audioSession = await AudioSession.instance;
      final handler = app_main.mediaHandler = MediaHandler(player);
      final rows = songs(['first', 'missing', 'good']);
      final pages = _Pages(
          Playlist(
              title: 'Paged songs',
              playlistId: reference.playlistId,
              author: '',
              videoCount: rows.length,
              videos: rows.take(2).toList()),
          reference);
      addTearDown(pages.controller.close);
      metadata.unavailableAttempts['missing'] = 1;
      await player.playPlaylist(pages.videos,
          reference: reference,
          playlistLoader: pages,
          fromMusic: true,
          audio: true);
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      player.setEvent(const MediaEvent(state: MediaState.completed));
      await until((state) => state.currentlyPlaying?.videoId == 'missing');
      expect(handler.playbackState.value.playing, isTrue);

      pages.publish(rows, complete: true);
      await until((state) => state.currentlyPlaying?.videoId == 'good');
      player.setEvent(const MediaEvent(state: MediaState.buffering));
      expect(handler.playbackState.value.playing, isTrue);
      expect(handler.playbackState.value.processingState,
          AudioProcessingState.buffering);
    });

    test('a final page without a successor leaves the missing song retryable',
        () async {
      final rows = songs(['missing']);
      final pages = _Pages(
          Playlist(
              title: 'Paged songs',
              playlistId: reference.playlistId,
              author: '',
              videoCount: 1,
              videos: rows),
          reference);
      addTearDown(pages.controller.close);
      metadata.unavailableAttempts['missing'] = 1;
      await player.playPlaylist(pages.videos,
          reference: reference,
          playlistLoader: pages,
          fromMusic: true,
          audio: true);
      pages.publish(rows, complete: true);
      await until((state) => state.mediaEvent.state == MediaState.error);
      expect(player.state.currentQueueId, playbackQueueId(rows.single));
      expect(player.state.isPlaying, isFalse);
      expect(metadata.musicRequests, ['missing']);
    });
  });

  group('Music repeat at EOF across a temporary focus loss', () {
    final loss = AudioInterruptionEvent(true, AudioInterruptionType.pause);
    final gain = AudioInterruptionEvent(false, AudioInterruptionType.pause);
    const completed = MediaEvent(state: MediaState.completed);
    const paused =
        MediaEvent(state: MediaState.ready, type: MediaEventType.pause);
    late _MediaSessionPlayer session;
    late MediaHandler handler;
    late List<MediaCommand> commands;
    void Function(MediaCommand)? onNewCommand;
    late String occurrence;

    setUp(() async {
      await player.close();
      player = session = _MediaSessionPlayer(PlayerState.init(null), settings);
      player.audioSession = await AudioSession.instance;
      app_main.mediaHandler = handler = MediaHandler(player);
      await player.playPlaylist([
        entries.first.copyWith(
            musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
            adaptiveFormats: const [],
            formatStreams: const []),
      ],
          reference: reference,
          audio: true,
          fromMusic: true,
          startAt: const Duration(seconds: 20));
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      occurrence = player.state.currentQueueId!;
      commands = [];
      onNewCommand = null;
      session.onNewCommand = (command) {
        commands.add(command);
        onNewCommand?.call(command);
      };
    });

    Future<void> interruptAtEnd({required bool beforeEnd}) async {
      session.completionStarted = Completer<void>();
      final release = session.releaseCompletion = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      if (beforeEnd) {
        player.handleAudioInterruption(loss);
        player.setEvent(paused);
      }
      player.setEvent(completed);
      await session.completionStarted!.future
          .timeout(const Duration(seconds: 2));
      if (!beforeEnd) {
        player.handleAudioInterruption(loss);
        player.setEvent(paused);
      }
      release.complete();
      await Future<void>.delayed(Duration.zero);
      expect(player.state.currentQueueId, occurrence);
      expect(player.state.position, const Duration(seconds: 20));
      expect(commands, isEmpty);
      expect(handler.playbackState.value.playing, isFalse);
    }

    for (final repeat in [PlayerRepeat.repeatOne, PlayerRepeat.repeatAll]) {
      for (final beforeEnd in [true, false]) {
        test('$repeat recovers once (focus loss before EOF=$beforeEnd)',
            () async {
          await settings.setRepeatMode(repeat);
          await interruptAtEnd(beforeEnd: beforeEnd);
          final replayType = repeat == PlayerRepeat.repeatOne
              ? MediaCommandType.play
              : MediaCommandType.switchVideo;
          final generation = player.backendPlaybackGeneration;
          final replay = Completer<void>();
          // Queue state emissions can carry the initial switch command while
          // the new source loads. Wait for the recorder to see a new command.
          onNewCommand = (command) {
            if (command.type == replayType && !replay.isCompleted) {
              replay.complete();
            }
          };
          player.handleAudioInterruption(gain);
          player.handleAudioInterruption(gain);
          await replay.future.timeout(const Duration(seconds: 2));

          expect(player.state.currentQueueId, occurrence);
          expect(player.state.playQueue, isEmpty);
          expect(player.state.playedVideos, isEmpty);
          final types = commands.map((command) => command.type);
          if (repeat == PlayerRepeat.repeatOne) {
            expect(types, [MediaCommandType.seek, MediaCommandType.play]);
            expect(player.state.position, Duration.zero);
            expect(player.backendPlaybackGeneration, generation);
          } else {
            expect(types, [MediaCommandType.switchVideo]);
            expect(player.backendPlaybackGeneration, generation + 1);
            final switching = commands.single.value as SwitchVideoValue;
            expect(switching.startAt, Duration.zero);
            expect(playbackQueueId(switching.video), occurrence);
          }
        });
      }

      for (final change in [
        'Pause',
        'Stop',
        'permanent focus loss',
        'repeat disabled',
        'autoplay disabled',
        'paused replacement',
      ]) {
        test('$repeat stays stopped on focus gain after $change', () async {
          await settings.setRepeatMode(repeat);
          await interruptAtEnd(beforeEnd: true);
          switch (change) {
            case 'Pause':
              await handler.pause();
            case 'Stop':
              await handler.stop();
            case 'permanent focus loss':
              player.handleAudioInterruption(
                  AudioInterruptionEvent(true, AudioInterruptionType.unknown));
            case 'repeat disabled':
              await settings.setRepeatMode(PlayerRepeat.noRepeat);
            case 'autoplay disabled':
              await settings.setAutoplayQueue(false);
            case 'paused replacement':
              await player.playVideo([
                const Video(
                    videoId: 'replacement',
                    lengthSeconds: 100,
                    adaptiveFormats: [],
                    formatStreams: [],
                    musicMetadata:
                        MusicMetadata(title: 'Replacement', artist: 'Artist')),
              ], audio: true, playing: false, fromMusic: true);
          }
          await Future<void>.delayed(Duration.zero);
          commands.clear();
          final current = player.state.currentQueueId;
          final position = player.state.position;

          player.handleAudioInterruption(gain);
          await Future<void>.delayed(Duration.zero);
          expect(commands, isEmpty);
          expect(player.state.currentQueueId, current);
          expect(player.state.position, position);
          expect(player.state.isPlaying, isFalse);
          expect(handler.playbackState.value.playing, isFalse);
        });
      }
    }
  });

  group('temporary audio focus at Music EOF', () {
    setUp(() async {
      await settings.setSongTransitionMode(SongTransitionMode.pause);
      await settings.setSongTransitionSeconds(1);
      final songs = [
        for (final id in ['a', 'b', 'c'])
          Video(
              videoId: id,
              lengthSeconds: 100,
              adaptiveFormats: const [],
              formatStreams: const [],
              musicMetadata: MusicMetadata(title: id, artist: 'Artist')),
      ];
      await player.playVideo(songs, audio: true, fromMusic: true);
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
    });

    for (final focusBeforeEnd in [true, false]) {
      test(
          'resumes the next occurrence once (focus before EOF=$focusBeforeEnd)',
          () async {
        final loss = AudioInterruptionEvent(true, AudioInterruptionType.pause);
        if (focusBeforeEnd) player.handleAudioInterruption(loss);
        player.setEvent(const MediaEvent(state: MediaState.completed));
        if (!focusBeforeEnd) player.handleAudioInterruption(loss);
        await Future<void>.delayed(const Duration(milliseconds: 1050));
        expect(player.state.currentQueueId, 'a');
        expect(player.state.playQueue, ['b', 'c']);
        expect(player.state.playedVideos, isEmpty);

        final next = player.stream.firstWhere((s) => s.currentQueueId == 'b');
        player.handleAudioInterruption(
            AudioInterruptionEvent(false, AudioInterruptionType.pause));
        await next.timeout(const Duration(seconds: 3));
        expect(player.state.playedVideos, ['a']);
        expect(player.state.playQueue, ['c']);
      });
    }

    test('an explicit pause cancels the pending advance on focus gain',
        () async {
      player.setEvent(const MediaEvent(state: MediaState.completed));
      player.handleAudioInterruption(
          AudioInterruptionEvent(true, AudioInterruptionType.pause));
      player.pause();
      player.handleAudioInterruption(
          AudioInterruptionEvent(false, AudioInterruptionType.pause));
      await Future<void>.delayed(const Duration(milliseconds: 1050));
      expect(player.requestedPlaying, isFalse);
      expect(player.state.currentQueueId, 'a');
      expect(player.state.playedVideos, isEmpty);
      expect(player.state.playQueue, ['b', 'c']);
    });
  });

  for (final latePage in [false, true]) {
    test(
        'time awaiting a new Music page counts towards its gap (late=$latePage)',
        () async {
      await settings.setSongTransitionMode(SongTransitionMode.pause);
      await settings.setSongTransitionSeconds(1);
      final ordered = assignPlaylistEntryIds(entries
          .take(2)
          .map((video) => video.copyWith(
              adaptiveFormats: const [],
              formatStreams: const [],
              musicMetadata:
                  MusicMetadata(title: video.videoId, artist: 'Artist')))
          .toList());
      final pages = _Pages(
          Playlist(
              title: 'Test',
              playlistId: reference.playlistId,
              author: '',
              videoCount: ordered.length,
              videos: [ordered.first]),
          reference);
      addTearDown(pages.controller.close);
      await player.playPlaylist(pages.videos,
          reference: reference, playlistLoader: pages, audio: true);
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      final waiting = Completer<void>();
      void waitingForPage() {
        if (!waiting.isCompleted) waiting.complete();
      }

      player.playlistLoadingRevision.addListener(waitingForPage);
      final elapsed = Stopwatch()..start();
      player.setEvent(const MediaEvent(state: MediaState.completed));
      await waiting.future.timeout(const Duration(seconds: 3));
      player.playlistLoadingRevision.removeListener(waitingForPage);
      if (latePage) {
        await Future<void>.delayed(const Duration(milliseconds: 1050));
      }
      expect(player.state.currentlyPlaying?.videoId, 'a');
      final next =
          player.stream.firstWhere((s) => s.currentlyPlaying?.videoId == 'b');
      pages.publish(ordered, complete: true);
      await Future<void>.delayed(Duration.zero);
      final target = player.openingMusicEntry ?? player.state.currentlyPlaying;
      expect(target?.videoId, latePage ? 'b' : 'a');
      await next.timeout(const Duration(seconds: 3));
      expect(elapsed.elapsedMilliseconds, greaterThanOrEqualTo(990));
    });
  }

  group('Next while Repeat song waits for another page', () {
    late List<Video> songs;
    late _Pages pages;
    const playhead = Duration(seconds: 8);

    setUp(() async {
      await settings.setRepeatMode(PlayerRepeat.repeatOne);
      songs = assignPlaylistEntryIds([
        for (final song in entries.take(2))
          song.copyWith(
              adaptiveFormats: const [],
              formatStreams: const [],
              musicMetadata: MusicMetadata(title: song.videoId, artist: 'Band'))
      ]);
      pages = _Pages(
          Playlist(
              title: 'Waiting',
              playlistId: reference.playlistId,
              author: '',
              videoCount: songs.length,
              videos: [songs.first]),
          reference);
      addTearDown(pages.controller.close);
      await player.playPlaylist(pages.videos,
          audio: true, reference: reference, playlistLoader: pages);
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      await player.onProgress(playhead);
    });

    for (final (reachesEnd, autoplay) in [
      (false, true),
      (true, true),
      (true, false)
    ]) {
      test(
          'advances once the next page arrives '
          '(EOF: $reachesEnd, autoplay: $autoplay)', () async {
        await settings.setAutoplayQueue(autoplay);
        player.playNext();
        expect(player.state.position, playhead);
        if (reachesEnd) {
          player.setEvent(const MediaEvent(state: MediaState.completed));
          await Future<void>.delayed(Duration.zero);
          expect(player.state.position, playhead);
        }
        expect(player.state.playedVideos, isEmpty);

        final next = player.stream.firstWhere(
            (state) => state.currentQueueId == playbackQueueId(songs.last));
        pages.publish(songs, complete: true);
        await next.timeout(const Duration(seconds: 2));
        expect(player.state.playedVideos, [playbackQueueId(songs.first)]);
      });
    }

    test('a newer Previous cancels the pending Next', () async {
      player.playNext();
      expect(player.state.position, playhead);
      player.playPrevious();
      expect(player.state.position, Duration.zero);
      pages.publish(songs, complete: true);
      await Future<void>.delayed(Duration.zero);
      expect(player.state.currentQueueId, playbackQueueId(songs.first));
      expect(player.state.playedVideos, isEmpty);
      expect(player.state.playQueue, [playbackQueueId(songs.last)]);
    });
  });

  group('Music waiting for a playlist page', () {
    late List<Video> songs;
    late _Pages pages;
    late MediaHandler handler;

    setUp(() async {
      await player.close();
      player = _MediaSessionPlayer(PlayerState.init(null), settings);
      player.audioSession = await AudioSession.instance;
      app_main.mediaHandler = handler = MediaHandler(player);
      songs = assignPlaylistEntryIds([
        for (final song in entries.take(2))
          song.copyWith(
              adaptiveFormats: const [],
              formatStreams: const [],
              musicMetadata: MusicMetadata(title: song.videoId, artist: 'Band'))
      ]);
      pages = _Pages(
          Playlist(
              title: 'Waiting',
              playlistId: reference.playlistId,
              author: '',
              videoCount: 2,
              videos: [songs.first]),
          reference);
      addTearDown(pages.controller.close);
      await player.playPlaylist(pages.videos,
          audio: true, reference: reference, playlistLoader: pages);
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      final waiting = Completer<void>();
      void changed() {
        if (!waiting.isCompleted) waiting.complete();
      }

      player.playlistLoadingRevision.addListener(changed);
      player.setEvent(const MediaEvent(state: MediaState.completed));
      await waiting.future.timeout(const Duration(seconds: 2));
      player.playlistLoadingRevision.removeListener(changed);
      expect(handler.playbackState.value.playing, isTrue);
      expect(handler.playbackState.value.processingState,
          AudioProcessingState.buffering);
    });

    for (final change in ['autoplay off', 'repeat one', 'focus loss']) {
      test('changing $change ends the active page wait immediately', () async {
        switch (change) {
          case 'autoplay off':
            await settings.setAutoplayQueue(false);
          case 'repeat one':
            await settings.setRepeatMode(PlayerRepeat.repeatOne);
          case 'focus loss':
            player.handleAudioInterruption(
                AudioInterruptionEvent(true, AudioInterruptionType.unknown));
        }
        await Future<void>.delayed(Duration.zero);
        final session = handler.playbackState.value;
        expect(
            session.playing &&
                session.processingState == AudioProcessingState.buffering,
            isFalse,
            reason: 'No page should hold the service after $change');
        pages.publish(songs, complete: true);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(player.state.currentQueueId, playbackQueueId(songs.first));
      });
    }

    for (final change in ['none', 'autoplay off', 'focus loss']) {
      test('page failure releases the service and retry honors $change',
          () async {
        final stopped =
            handler.playbackState.firstWhere((state) => !state.playing);
        pages.publish([songs.first], error: StateError('Page unavailable'));
        await stopped.timeout(const Duration(seconds: 2));
        if (change == 'autoplay off') await settings.setAutoplayQueue(false);
        if (change == 'focus loss') {
          player.handleAudioInterruption(
              AudioInterruptionEvent(true, AudioInterruptionType.unknown));
        }
        player.retryPlaylistLoading();
        expect(pages.loading, isTrue);
        pages.publish(songs, complete: true);
        if (change == 'none') {
          await player.stream
              .firstWhere((state) =>
                  state.currentQueueId == playbackQueueId(songs.last))
              .timeout(const Duration(seconds: 2));
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(player.state.currentQueueId, playbackQueueId(songs.first));
          expect(player.state.playQueue, [playbackQueueId(songs.last)]);
          expect(handler.playbackState.value.playing, isFalse);
        }
      });
    }

    test('explicit Next after a page failure can advance with autoplay off',
        () async {
      final stopped =
          handler.playbackState.firstWhere((state) => !state.playing);
      pages.publish([songs.first], error: StateError('Page unavailable'));
      await stopped.timeout(const Duration(seconds: 2));
      await settings.setAutoplayQueue(false);
      await handler.skipToNext();
      player.retryPlaylistLoading();
      final next = player.stream.firstWhere(
          (state) => state.currentQueueId == playbackQueueId(songs.last));
      pages.publish(songs, complete: true);
      await next.timeout(const Duration(seconds: 2));
      expect(player.state.playedVideos, [playbackQueueId(songs.first)]);
    });
  });

  for (final (manualNext, interruption) in [
    (false, null),
    (false, 'autoplay off'),
    (false, 'pause'),
    (false, 'page failure'),
    (true, null),
    (true, 'pause'),
    (true, 'page failure'),
    (true, 'final empty page'),
  ]) {
    test(
        'Listen retains foreground while waiting for a page '
        '(manual Next=$manualNext, $interruption)', () async {
      await player.close();
      player = _MediaSessionPlayer(PlayerState.init(null), settings);
      player.audioSession = await AudioSession.instance;
      final handler = app_main.mediaHandler = MediaHandler(player);
      final ordered = assignPlaylistEntryIds(entries.take(2));
      final pages = _Pages(
          Playlist(
              title: 'Waiting',
              playlistId: reference.playlistId,
              author: '',
              videoCount: ordered.length,
              videos: [ordered.first]),
          reference);
      addTearDown(pages.controller.close);
      await player.playPlaylist(pages.videos,
          reference: reference, playlistLoader: pages, audio: true);
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      final waiting = Completer<void>();
      void changed() {
        if (!waiting.isCompleted) waiting.complete();
      }

      player.playlistLoadingRevision.addListener(changed);
      player.setEvent(const MediaEvent(state: MediaState.completed));
      await waiting.future.timeout(const Duration(seconds: 2));
      player.playlistLoadingRevision.removeListener(changed);
      expect(handler.playbackState.value.playing, isTrue);
      expect(handler.playbackState.value.processingState,
          AudioProcessingState.buffering);
      if (manualNext) {
        await handler.skipToNext();
        player.setEvent(const MediaEvent(state: MediaState.buffering));
        expect(handler.playbackState.value.playing, isTrue);
        player.setEvent(const MediaEvent(state: MediaState.completed));
        expect(handler.playbackState.value.playing, isTrue);
      }
      if (interruption == null) {
        final next = player.stream
            .firstWhere((state) => state.currentlyPlaying?.videoId == 'b');
        pages.publish(ordered, complete: true);
        await next.timeout(const Duration(seconds: 2));
        player.setEvent(const MediaEvent(state: MediaState.buffering));
        expect(handler.playbackState.value.playing, isTrue);
      } else {
        final stopped =
            handler.playbackState.firstWhere((state) => !state.playing);
        switch (interruption) {
          case 'autoplay off':
            await settings.setAutoplayQueue(false);
          case 'pause':
            player.pause();
          case 'page failure':
            pages.publish([ordered.first],
                error: StateError('Page unavailable'));
          case 'final empty page':
            pages.publish([ordered.first], complete: true);
        }
        await stopped.timeout(const Duration(seconds: 2));
        if (interruption == 'pause' || interruption == 'autoplay off') {
          pages.publish(ordered, complete: true);
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(player.state.currentlyPlaying?.videoId, 'a');
      }
    });
  }

  test('a page boundary waits for metadata then continues with the next entry',
      () async {
    final ordered = assignPlaylistEntryIds(entries.take(2));
    final pages = _Pages(
        Playlist(
            title: 'Test',
            playlistId: 'PLtest',
            author: '',
            videoCount: 2,
            videos: ordered.take(1).toList()),
        reference);
    addTearDown(pages.controller.close);
    await player.playPlaylist(pages.videos,
        reference: reference, playlistLoader: pages);
    player.setEvent(const MediaEvent(state: MediaState.completed));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(player.state.currentlyPlaying?.videoId, 'a');
    expect(player.state.playedVideos, isEmpty);
    final next = player.stream
        .firstWhere((state) => state.currentlyPlaying?.videoId == 'b');
    pages.publish(ordered, complete: true);
    await next.timeout(const Duration(seconds: 2));
    expect(metadata.requests, ['a', 'b']);
    expect(player.state.playedVideos, [playbackQueueId(ordered.first)]);
    // Let the successful switch finish its guarded persistence writes.
    await Future<void>.delayed(const Duration(milliseconds: 20));
  });

  for (final replaceQueue in [false, true]) {
    test(
        'a live catalog page respects playback ownership (replaced=$replaceQueue)',
        () async {
      var browsing = true;
      final boundary = Completer<void>();
      final songs = assignPlaylistEntryIds(entries.map((video) =>
          video.copyWith(
              musicMetadata:
                  MusicMetadata(title: video.videoId, artist: 'Band'))));
      final prefix = Playlist(
          title: 'Catalog queue',
          playlistId: reference.playlistId,
          author: '',
          videoCount: songs.length,
          videos: songs.take(2).toList());
      final loader = PlaylistLoadSession.progressive(
          playlist: prefix,
          database: db,
          reference: reference,
          browserIsActive: () => browsing,
          ownerIsActive: () => true,
          fetch: (publish, isCurrent) async {
            publish(prefix, complete: false);
            await boundary.future;
            expect(isCurrent(), !replaceQueue);
            if (!isCurrent()) return;
            publish(prefix.copyWith(videos: songs), complete: true);
          });
      final fetching = loader.retry();
      await player.playPlaylist(prefix.videos,
          audio: true,
          fromMusic: true,
          reference: reference,
          playlistLoader: loader);
      expect(player.playlistComplete, isFalse);
      player.removeVideoFromQueue(playbackQueueId(songs[1]));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(player.savedSession!.playlistComplete, isTrue);
      browsing = false;
      if (replaceQueue) {
        await player.playVideo([entries.last.copyWith(videoId: 'replacement')]);
      }
      boundary.complete();
      await fetching;
      await Future<void>.delayed(Duration.zero);
      expect(player.playlistComplete, isTrue);
      expect(metadata.playlistRequests, isEmpty);
      if (replaceQueue) {
        expect(player.state.currentlyPlaying?.videoId, 'replacement');
        expect(player.state.playQueue, isEmpty);
      } else {
        expect(player.state.currentQueueId, playbackQueueId(songs.first));
        expect(player.state.playQueue.toList(),
            songs.skip(2).map(playbackQueueId).toList());
        final advanced = player.stream.firstWhere(
            (state) => state.currentQueueId == playbackQueueId(songs[2]));
        player.playNext();
        await advanced.timeout(const Duration(seconds: 2));
        expect(player.state.currentlyPlaying?.videoId, songs[2].videoId);
      }
    });
  }

  test('pause cancels an automatic wait at a page boundary', () async {
    final ordered = assignPlaylistEntryIds(entries.take(2));
    final pages = _Pages(
        Playlist(
            title: 'Test',
            playlistId: 'PLtest',
            author: '',
            videoCount: 2,
            videos: ordered.take(1).toList()),
        reference);
    addTearDown(pages.controller.close);
    await player.playPlaylist(pages.videos,
        reference: reference, playlistLoader: pages);
    player.setEvent(const MediaEvent(state: MediaState.completed));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    player.pause();
    pages.publish(ordered, complete: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(player.state.currentlyPlaying?.videoId, 'a');
    expect(metadata.requests, ['a']);
    expect(player.state.playQueue.toList(), [playbackQueueId(ordered.last)]);
  });

  test('the same loader can serve another selection without losing ownership',
      () async {
    final ordered = assignPlaylistEntryIds(entries);
    final pages = _Pages(
        Playlist(
            title: 'Test',
            playlistId: 'PLtest',
            author: '',
            videoCount: 4,
            videos: ordered),
        reference);
    addTearDown(pages.controller.close);
    await player.playPlaylist(ordered,
        reference: reference, playlistLoader: pages);
    await player.playPlaylist(ordered,
        reference: reference, startIndex: 2, playlistLoader: pages);
    expect(pages.owners, 1);
    await player.playVideo([entries.last]);
    expect(pages.owners, 0);
  });

  test('versioned sessions keep playlist context and read legacy data', () {
    final session = PlaybackSession(
        videos: entries,
        currentId: 'b',
        seconds: 94,
        playlistReference: reference,
        playlistComplete: true);
    final encoded = jsonDecode(session.encode()) as Map<String, dynamic>;
    expect(encoded['version'], 2);
    final restored = PlaybackSession.decode(session.encode())!;
    expect(restored.playlistReference, reference);
    expect(restored.playlistComplete, isTrue);
    expect(restored.videos[1].index, 1);
    final legacy = {...encoded, 'version': 1}
      ..remove('playlistReference')
      ..remove('playlistComplete');
    expect(PlaybackSession.decode(jsonEncode(legacy))!.seconds, 94);
    expect(
        PlaybackSession.decode(jsonEncode(legacy))!.playlistReference, isNull);
    expect(
        PlaybackSession.decode(jsonEncode(legacy))!.playlistComplete, isFalse);
  });

  Future<({LocalMusicLibrary library, Uri uri, Uri movedUri})> openDeviceFolder(
      {bool Function()? isAllowed, bool Function()? isMoved}) async {
    const tree = 'content://documents/tree/primary%3AMusic';
    const uri = '$tree/document/primary%3AMusic%2Ftrack.m4a';
    const movedUri = '$tree/document/primary%3AMusic%2FNew%2Ftrack.m4a';
    final oldKey = 'a' * 64;
    final newTrackKey = 'b' * 64;
    final oldTrackId = 'device:${'c' * 64}';
    final newTrackId = 'device:$newTrackKey';
    const channel = MethodChannel('com.github.dvbeckwitt.videre/local_music');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final library = LocalMusicLibrary.instance;
    var confirmed = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final moved = isMoved?.call() ?? false;
      switch (call.method) {
        case 'getFolder' || 'pickFolder':
          return {'uri': tree, 'name': 'Music', 'selectionId': 'device-grant'};
        case 'listTracks':
          return [
            {
              'uri': moved ? movedUri : uri,
              'title': 'File',
              'visibilityKey': moved ? 'd' * 64 : oldKey,
              'identityKey': moved ? newTrackKey : 'c' * 64,
              'contentAdvisory': 1,
            },
          ];
        case 'listMovedFileRepairs':
          return moved && !confirmed
              ? {
                  'missing': [
                    {
                      'id': oldTrackId,
                      'title': 'File',
                      'candidates': [
                        {'id': newTrackId, 'reason': 'revision'},
                      ],
                    },
                  ],
                  'missingPlaylistIds': {oldKey: oldTrackId},
                }
              : <String, Object>{};
        case 'confirmMovedFileRepair':
          expect(call.arguments['candidateId'], newTrackId);
          confirmed = true;
          return {
            'aliases': {oldTrackId: newTrackId},
            'playlistAliases': {oldKey: newTrackId},
          };
        case 'checkFolderAccess':
          return isAllowed?.call() ?? true;
        case 'forgetFolder':
          return null;
      }
      throw MissingPluginException();
    });
    addTearDown(() async {
      await library.disable();
      messenger.setMockMethodCallHandler(channel, null);
    });
    expect(await library.chooseFolder(), isTrue);
    return (
      library: library,
      uri: Uri.parse(uri),
      movedUri: Uri.parse(movedUri)
    );
  }

  test('indexed Music collection starts at the selected mixed queue occurrence',
      () async {
    final folder = await openDeviceFolder();
    final device = devicePlaylistVideo(folder.library.tracks.single)!;
    Video catalog(String id) => Video(
        videoId: id, musicMetadata: MusicMetadata(title: id, artist: 'Artist'));
    final tracks = [
      device,
      catalog('catalog0001'),
      device,
      catalog('catalog0002'),
      catalog('catalog0003'),
    ];
    await settings.setShuffle(true);
    expect(settings.state.playerShuffleMode, isTrue);

    await player.playMusicCollectionQueue(tracks,
        queueTitle: 'Music history', startIndex: 2);

    final queue = player.state.videos;
    final ids = queue.map(playbackQueueId).toList();
    expect(queue.map((video) => video.videoId),
        tracks.map((video) => video.videoId));
    expect(ids.toSet(), hasLength(tracks.length));
    expect(player.state.currentlyPlaying?.videoId, device.videoId);
    expect(player.state.currentQueueId, ids[2]);
    expect(player.state.playedVideos, ids.take(2).toList());
    expect(player.state.playQueue, ids.skip(3).toList());
    expect(metadata.musicRequests, isEmpty);
  });

  test('device playlist occurrences play locally and keep their stored order',
      () async {
    var allowed = true;
    var moved = false;
    final (library: library, uri: uri, movedUri: movedUri) =
        await openDeviceFolder(isAllowed: () => allowed, isMoved: () => moved);
    final device = devicePlaylistVideo(library.tracks.single)!;
    const catalog = Video(
        videoId: 'catalog0001',
        musicMetadata: MusicMetadata(title: 'Catalog', artist: 'Artist'));
    final id = await service
        .createLocalPlaylistWithEntries('Mixed', [device, catalog, device]);
    final playlist =
        service.getLocalPlaylists().singleWhere((row) => row.playlistId == id);
    final reference = PlaylistReference.forPlaylist(playlist, db);
    await player.playPlaylist(playlist.videos,
        reference: reference, startIndex: 2, fromMusic: true, audio: true);
    final queue = player.state.videos;
    final selected = player.state.currentlyPlaying!;
    expect(selected.videoId, device.videoId);
    expect(playbackQueueId(selected), playbackQueueId(queue.last));
    expect(playbackQueueId(queue.first), isNot(playbackQueueId(queue.last)));
    expect(metadata.musicRequests, isEmpty);
    final audio = await resolveAudioPlaybackSources(
        video: selected,
        offlineVideo: null,
        sessionId: 'test',
        isCurrent: () => true);
    expect((audio!.sources.single as ProgressiveAudioSource).uri, uri);

    final snapshot = PlaybackSession.decode(PlaybackSession(
            videos: queue,
            playlistEntries: queue,
            playlistReference: reference,
            localSelectionId: library.selectionId,
            audio: true,
            currentId: playbackQueueId(selected),
            seconds: 12)
        .encode())!;
    expect(snapshot.currentDeviceId, device.videoId);
    expect(snapshot.currentId, playbackQueueId(queue.last));

    await player.skipToVideo(1);
    expect(metadata.musicRequests, [catalog.videoId]);
    await player.skipToVideo(0);
    expect(player.state.currentlyPlaying?.videoId, device.videoId);
    expect(metadata.musicRequests, [catalog.videoId]);

    expect(await library.setHideExplicitTracks(true), isTrue);
    expect(player.state.currentlyPlaying?.videoId, device.videoId);
    await expectLater(
        player.playPlaylist(playlist.videos,
            reference: reference, startIndex: 2, fromMusic: true, audio: true),
        throwsStateError);
    expect(player.state.videos, queue);
    expect(await library.setHideExplicitTracks(false), isTrue);

    await player.skipToVideo(1);
    moved = true;
    await library.refresh();
    expect(
        player.state.videos.map(playbackQueueId), queue.map(playbackQueueId));
    await player.skipToVideo(2);
    expect(player.state.currentlyPlaying?.videoId, catalog.videoId);

    final missing = library.movedFileRepairs.single;
    expect(
        await library.confirmMovedFileRepair(
            missing, missing.candidates.single),
        isTrue);
    await player.skipToVideo(2);
    expect(player.state.currentQueueId, playbackQueueId(queue.last));
    final repairedAudio = await resolveAudioPlaybackSources(
        video: player.state.currentlyPlaying,
        offlineVideo: null,
        sessionId: 'test',
        isCurrent: () => true);
    expect((repairedAudio!.sources.single as ProgressiveAudioSource).uri,
        movedUri);

    allowed = false;
    await library.revalidate();
    expect(player.state.videos, isEmpty);
    expect(player.state.isClosing, isTrue);
    final retained =
        service.getLocalPlaylists().singleWhere((row) => row.playlistId == id);
    expect(jsonEncode(retained.toJson()), jsonEncode(playlist.toJson()));
    await expectLater(
        resolveAudioPlaybackSources(
            video: selected,
            offlineVideo: null,
            sessionId: 'test',
            isCurrent: () => true),
        throwsStateError);
  });

  test('catalog queue accepts only authorized device selection occurrences',
      () async {
    final folder = await openDeviceFolder();
    final device = devicePlaylistVideo(folder.library.tracks.single)!;
    const catalog = Video(
        videoId: 'catalog0001',
        musicMetadata: MusicMetadata(title: 'Catalog', artist: 'Artist'));
    const untouched = Video(
        videoId: 'catalog0002',
        musicMetadata: MusicMetadata(title: 'Untouched', artist: 'Artist'));
    await player.playMusicCollectionQueue([catalog, untouched],
        queueTitle: 'Selection fixture');
    await player.onProgress(const Duration(seconds: 37));
    final current = player.state.currentlyPlaying;
    final playhead = player.state.position;
    final selection = [device, catalog, device];
    expect(player.canEnqueueMusicSongs(selection), isTrue);
    expect(await player.enqueueMusicSongs(selection, next: true), isTrue);
    final queue = player.state.videos;
    expect(queue.map((video) => video.videoId), [
      catalog.videoId,
      device.videoId,
      catalog.videoId,
      device.videoId,
      untouched.videoId,
    ]);
    expect(queue.map(playbackQueueId).toSet(), hasLength(5));
    expect(player.state.currentlyPlaying, same(current));
    expect(player.state.position, playhead);

    expect(await folder.library.setHideExplicitTracks(true), isTrue);
    final eligibleQueue = player.state.videos;
    expect(player.canEnqueueMusicSongs(selection), isFalse);
    expect(await player.enqueueMusicSongs(selection, next: false), isFalse);
    expect(player.state.videos, eligibleQueue);
    expect(player.state.currentlyPlaying, same(current));
    expect(player.state.position, playhead);
  });
}
