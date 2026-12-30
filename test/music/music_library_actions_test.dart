import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:back_button_interceptor/back_button_interceptor.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/music/services/cached_music.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/download_source_plan.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/models/music_download_format.dart';
import 'package:clipious/downloads/models/music_offline_policy.dart';
import 'package:clipious/downloads/services/explicit_music_download.dart';
import 'package:clipious/downloads/views/components/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_globals;
import 'package:clipious/music/models/music_card_origin.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/models/ranked_music_chart.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_chart_playback.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/services/music_listening_history.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/views/components/music_library_actions.dart';
import 'package:clipious/music/views/components/music_player.dart';
import 'package:clipious/music/views/components/music_playback_artwork.dart';
import 'package:clipious/music/views/components/music_ranked_chart.dart';
import 'package:clipious/music/views/components/music_recommendation_collection.dart';
import 'package:clipious/music/views/components/music_song_selection_bar.dart';
import 'package:clipious/music/views/components/suspended_music_controls.dart';
import 'package:clipious/music/views/screens/music.dart';
import 'package:clipious/music/views/screens/music_automatic_collections.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/music_selection_feedback.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/models/playback_session_persistence.dart';
import 'package:clipious/player/models/named_music_queue.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/player.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/recommendations/music_playlist_recommendation_exclusions.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/views/components/compact_video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';
import 'music_recommendation_playability_fixture.dart';

class _App extends AppCubit {
  _App() : super(AppState(0, null, HomeLayout())) {
    intentDataStreamSubscription = const Stream.empty().listen((_) {});
  }

  @override
  onReady() {}

  @override
  initState() {}

  void profileChanged(String id) => emit(state.copyWith(profileId: id));

  void useServer(Server server) => emit(state.copyWith(server: server));
}

class _PausedLibrary extends Service {
  final appendStarted = Completer<void>();
  final release = Completer<void>();

  @override
  Future<({int changed, int appended})> appendLocalPlaylistEntriesWithResult(
    String playlistId,
    List<Video> videos, {
    bool allowDuplicates = false,
    bool enrichExistingMusic = false,
    IDbClient? database,
    bool Function()? isCurrent,
  }) async {
    appendStarted.complete();
    await release.future;
    return super.appendLocalPlaylistEntriesWithResult(
      playlistId,
      videos,
      allowDuplicates: allowDuplicates,
      enrichExistingMusic: enrichExistingMusic,
      database: database,
      isCurrent: isCurrent,
    );
  }
}

class _RadioSeedService extends Service {
  final requested = <String>[];
  final source = Completer<Video>();

  @override
  Future<Video> getMusicVideo(String id,
      {Server? serverOverride,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) {
    requested.add(id);
    return source.future;
  }
}

class _Downloads implements DownloadManagerCubit {
  _Downloads(
      {this.state = const DownloadManagerState(),
      this.destinationPicker,
      this.destinationReady = true,
      this.acceptsDownload = true});

  final Future<bool>? destinationPicker;
  final bool destinationReady;
  final bool acceptsDownload;
  int destinationRequests = 0;

  @override
  Future<bool> prepareMusicDownloads() async {
    destinationRequests++;
    if (destinationPicker case final picker?) return picker;
    return destinationReady;
  }

  @override
  final DownloadManagerState state;

  final calls = <({
    String id,
    bool audioOnly,
    String quality,
    MusicOfflinePolicy? musicPolicy,
    DownloadContainer? container,
    Video? video,
    DownloadSourcePlan? sourcePlan,
  })>[];

  @override
  Stream<DownloadManagerState> get stream => const Stream.empty();

  @override
  Future<bool> verifyPlaybackFile(DownloadedVideo video) async => true;

  @override
  bool Function() captureDownloadControl(DownloadedVideo video) {
    expect(video.downloadComplete, isFalse);
    expect(state.videos, contains(video));
    return () => fail('Opening song actions must not change the download.');
  }

  @override
  Future<bool> Function() captureVideoDeletion(DownloadedVideo video) {
    expect(state.videos, contains(video));
    return () => fail('Opening song actions must not delete the download.');
  }

  final verified = <DownloadedVideo>[];

  @override
  Future<List<DownloadedVideo>> availableForPlayback(
      Iterable<DownloadedVideo> rows) async {
    verified.addAll(rows);
    return rows.toList();
  }

  @override
  Future<bool> addDownload(String videoId,
      {String quality = '720p',
      bool audioOnly = false,
      MusicOfflinePolicy? musicPolicy,
      Video? video,
      DownloadContainer? container,
      String? audioTrackId,
      String? captionLabel,
      DownloadSourcePlan? sourcePlan,
      bool publicContent = false,
      Server? originatingAccount,
      bool Function()? stillRequested,
      String? renditionSelection}) async {
    calls.add((
      id: videoId,
      audioOnly: audioOnly,
      quality: quality,
      musicPolicy: musicPolicy,
      container: container,
      video: video,
      sourcePlan: sourcePlan,
    ));
    return acceptsDownload;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _PlaybackPlayer extends TestPlayerCubit {
  _PlaybackPlayer(super.initialState, super.settings);

  List<Server>? instanceChoices;
  int instanceGeneration = 0;
  Object? instanceSelectionFailure;
  final browsedInstances = <(Video, Server, bool)>[];
  final activeInstances = <(Server, String?)>[];

  @override
  int get playbackInstanceChoiceGeneration =>
      super.playbackInstanceChoiceGeneration + instanceGeneration;

  @override
  bool get canChangePlaybackInstance =>
      instanceChoices != null &&
      state.currentlyPlaying?.canRoutePublicly == true;

  @override
  bool canPlayVideoOnInstance(Video video) =>
      instanceChoices != null && video.canRoutePublicly;

  @override
  Future<List<Server>> playbackInstanceChoices() async =>
      instanceChoices ?? const [];

  @override
  Future<List<Server>> playbackInstanceChoicesForVideo(Video video) =>
      playbackInstanceChoices();

  @override
  Future<void> playVideoOnInstance(Video video, Server choice,
      {required int expectedGeneration,
      bool audio = false,
      bool Function()? isCurrent}) async {
    expect(isCurrent?.call(), isTrue);
    browsedInstances.add((video, choice, audio));
  }

  @override
  Future<void> selectPlaybackInstance(Server choice,
      {required int expectedGeneration}) async {
    activeInstances.add((choice, state.currentQueueId));
    if (instanceSelectionFailure case final failure?) {
      instanceGeneration++;
      throw failure;
    }
  }

  final calls = <({
    List<Video> videos,
    bool? audio,
    int? startIndex,
    Duration? startAt,
    bool fromMusic,
  })>[];
  final offlineCalls = <List<DownloadedVideo>>[];
  final resultSongs = <Video>[];
  int queueReplacements = 0;
  Zone? enqueueZone;
  PlaylistReference? enqueuedRecommendationSource;
  PlaylistReference? playedRecommendationSource;
  bool acknowledgePause = false;

  @override
  void pause() {
    super.pause();
    if (acknowledgePause) emit(state.copyWith(isPlaying: false));
  }

  @override
  int get playlistGeneration => super.playlistGeneration + queueReplacements;

  @override
  Future<bool> enqueueMusicSongs(List<Video> selection,
      {required bool next,
      List<DownloadedVideo>? downloads,
      PlaylistReference? recommendationSource}) {
    enqueuedRecommendationSource = recommendationSource;
    return (enqueueZone ?? Zone.current).run(() => super.enqueueMusicSongs(
        selection,
        next: next,
        downloads: downloads,
        recommendationSource: recommendationSource));
  }

  @override
  Future<void> playVideo(List<Video> videos,
      {bool? audio,
      Duration? startAt,
      bool? playing,
      int? startIndex,
      String? queueTitle,
      bool fromMusic = false,
      bool songTap = false,
      bool collectionDetail = false,
      PlaylistReference? recommendationSource}) async {
    playedRecommendationSource = recommendationSource;
    calls.add((
      videos: List.of(videos),
      audio: audio,
      startIndex: startIndex,
      startAt: startAt,
      fromMusic: fromMusic,
    ));
  }

  @override
  Future<void> playMusicResultSong(Video song,
      {Duration? startAt,
      String? queueTitle,
      MusicCardOrigin? cardOrigin,
      bool Function()? isCurrent}) async {
    if (isCurrent?.call() != false) resultSongs.add(song);
  }

  @override
  Future<void> playOfflineVideos(List<DownloadedVideo> videos,
      {int startIndex = 0,
      bool fromMusic = false,
      bool songTap = false}) async {
    offlineCalls.add(List.of(videos));
  }
}

class _SongOperationCatalog extends MusicCatalogService {
  final previews = <({
    String id,
    Completer<MusicTrack> result,
    VideoLoadObserver observer,
  })>[];
  var related = Completer<List<MusicTrack>>();
  bool Function()? radioIsCurrent;
  List<String>? seeds;

  @override
  Future<MusicTrack> getSong(String videoId,
      {VideoLoadObserver? loadObserver}) {
    final result = Completer<MusicTrack>();
    previews.add((id: videoId, result: result, observer: loadObserver!));
    return result.future;
  }

  @override
  Future<List<MusicTrack>> getRelatedSongs(Iterable<String> seedIds,
      {bool Function()? isCurrent}) {
    seeds = seedIds.toList();
    radioIsCurrent = isCurrent;
    return related.future;
  }
}

class _ChartPlayer extends _PlaybackPlayer {
  _ChartPlayer(super.initialState, super.settings);

  final mixes = <(String, String?, String)>[];
  int selectionRevision = 0;

  @override
  bool get ownsAudioDecoder => true;

  @override
  int get musicSelectionRequestRevision =>
      super.musicSelectionRequestRevision + selectionRevision;

  @override
  Future<bool?> playMusicMix(Video seed,
      {required String queueTitle,
      bool keepMountedSeed = false,
      MusicCatalogService? catalog,
      required Future<List<MusicTrack>> Function(bool Function() isCurrent)
          loadCandidates,
      required bool Function() isCurrent}) async {
    if (!isCurrent()) return null;
    selectionRevision++;
    if (!isCurrent()) return null;
    mixes.add((seed.videoId, seed.queueEntryId, queueTitle));
    await loadCandidates(isCurrent);
    return true;
  }
}

class _ChartCatalog extends _SongOperationCatalog {
  final searches = <String>[];
  List<MusicTrack> candidates = const [];
  final pendingSearches = <String, Completer<void>>{};
  Completer<void>? pending;
  Object? error;

  @override
  Future<List<MusicTrack>> searchRankedChartCandidates(
      String query, bool Function() isCurrent,
      {required bool Function(MusicTrack) isPlausible,
      MusicChartSearchPage? listings,
      bool Function(MusicTrack)? isPreferred,
      required Comparator<MusicTrack> compare}) async {
    searches.add(query);
    await (pendingSearches[query] ?? pending)?.future;
    if (error case final failure?) throw failure;
    return candidates.where(isPlausible).toList()..sort(compare);
  }
}

class _PreviewPlatform extends JustAudioPlatform {
  final disposing = Completer<void>();
  final release = Completer<void>();
  final decoders = <String, _PreviewDecoder>{};
  Future<void> Function(LoadRequest)? beforeLoad;
  Future<void> Function(_PreviewDecoder)? beforePlay;

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async =>
      decoders[request.id] =
          _PreviewDecoder(request.id, beforeLoad, beforePlay);

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
          DisposeAllPlayersRequest request) async =>
      DisposeAllPlayersResponse();

  @override
  Future<DisposePlayerResponse> disposePlayer(
      DisposePlayerRequest request) async {
    if (!disposing.isCompleted) disposing.complete();
    await release.future;
    await decoders.remove(request.id)?.events.close();
    return DisposePlayerResponse();
  }
}

class _PreviewDecoder extends AudioPlayerPlatform {
  final Future<void> Function(LoadRequest)? beforeLoad;
  final Future<void> Function(_PreviewDecoder)? beforePlay;
  _PreviewDecoder(super.id, this.beforeLoad, this.beforePlay);

  final events = StreamController<PlaybackEventMessage>.broadcast();

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => events.stream;

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    await beforeLoad?.call(request);
    const duration = Duration(seconds: 15);
    events.add(PlaybackEventMessage(
      processingState: ProcessingStateMessage.ready,
      updateTime: DateTime.now(),
      updatePosition: Duration.zero,
      bufferedPosition: Duration.zero,
      duration: duration,
      icyMetadata: null,
      currentIndex: 0,
      androidAudioSessionId: null,
    ));
    return LoadResponse(duration: duration);
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    await beforePlay?.call(this);
    return PlayResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async =>
      SetVolumeResponse();
  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async =>
      SetSpeedResponse();
  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async =>
      SetLoopModeResponse();
  @override
  Future<SetShuffleModeResponse> setShuffleMode(
          SetShuffleModeRequest request) async =>
      SetShuffleModeResponse();
}

enum _HandoffOutcome {
  play,
  back,
  profileChanged,
  newerTap,
  newerPreview,
  proxyChanged
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const first = Video(
      videoId: 'firstsong01',
      title: 'First song',
      musicMetadata:
          MusicMetadata(title: 'First song', artist: 'Artist', album: 'Album'));
  const second = Video(
      videoId: 'secondsong2',
      title: 'Second song',
      musicMetadata: MusicMetadata(
          title: 'Second song', artist: 'Artist', album: 'Album'));
  const downloadAccount = Server(
      id: 'download-fixture', url: 'https://downloads.example', inUse: true);
  late Service previousService;
  late bool previousTv;
  late _App app;
  TestSettingsCubit? settings;
  _PlaybackPlayer? player;

  // Player teardown awaits this shared queue after the widget clock stops.
  setUpAll(() => PlaybackSessionPersistence.pendingWrites);
  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('videre/recommendations'),
            (_) async => throw MissingPluginException());
    previousService = service;
    previousTv = app_globals.isTv;
    app_globals.isTv = false;
    service = Service();
    db = await SembastSqfDb.createInMemory();
    usePlayableMusicFixtures(db);
    // Run the profile's queue setup on the real database clock.
    await db.saveSetting(SettingsValue(
        namedMusicQueuesSetting, NamedMusicQueue.encodeAll(const [])));
    app = _App();
    settings = null;
    player = null;
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('videre/recommendations'), null);
    await player?.close();
    await settings?.close();
    await app.close();
    await db.close();
    service = previousService;
    app_globals.isTv = previousTv;
  });

  List<Map> recordRecommendationEvents() {
    final events = <Map>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('videre/recommendations'),
            (call) async {
      final args = call.arguments as Map;
      events.addAll((args['events'] as List).cast<Map>());
      return {
        'state': <String, Object?>{},
        'ranked': <Object?>[],
        'summary': <String, Object?>{}
      };
    });
    return events;
  }

  test('explicit song saves learn while bulk saves and paused learning do not',
      () async {
    final events = recordRecommendationEvents();
    await MusicLibrarySession(app)
        .setBookmark(MusicLibraryEntry.song(first), saved: true);
    await RecommendationService.flushPending();
    expect(events.map((event) => event['type']), ['save']);
    final session = MusicLibrarySession(app);
    await session.saveToPlaylist(localWatchLaterId, [first]);
    await session.saveToPlaylist(localWatchLaterId, [first]);
    await RecommendationService.flushPending();
    expect(events.map((event) => event['type']), ['save', 'playlistAdd']);
    final source = PlaylistReference(
        kind: PlaylistSourceKind.local,
        playlistId: localWatchLaterId,
        profileId: db.profileId);
    await MusicPlaylistRecommendationExclusions.forDatabase(db)
        .setExcluded(source, excluded: true, isCurrent: () => true);
    expect(await session.saveToPlaylist(localWatchLaterId, [second]), 1);
    expect(
        await MusicLibrarySession(app, recommendationSource: source)
            .createPlaylist('Copy from excluded playlist', [first]),
        isTrue);
    await RecommendationService.flushPending();
    expect(events, hasLength(2));
    await MusicPlaylistRecommendationExclusions.forDatabase(db)
        .setExcluded(source, excluded: false, isCurrent: () => true);
    await MusicLibrarySession(app)
        .saveToPlaylist(localWatchLaterId, [first, second]);
    await RecommendationService.flushPending();
    expect(events, hasLength(2));
    await RecommendationService.forProfile(db, db.profileId)
        .setLearningEnabled(RecommendationDomain.music, false);
    await MusicLibrarySession(app)
        .setBookmark(MusicLibraryEntry.song(second), saved: true);
    await RecommendationService.flushPending();
    expect(events, hasLength(2));
    expect(
        MusicLibraryService.forProfile(db, db.profileId).entries, hasLength(2));
  });

  for (final insertFirst in [true, false]) {
    test(
        'single-song save learns from the committed membership (concurrent '
        '${insertFirst ? 'insert' : 'removal'})', () async {
      final events = recordRecommendationEvents();
      final writer = service;
      if (!insertFirst) {
        await writer.appendLocalPlaylistEntries(localWatchLaterId, [first]);
      }
      final paused = _PausedLibrary();
      service = paused;
      final saving =
          MusicLibrarySession(app).saveToPlaylist(localWatchLaterId, [first]);
      await paused.appendStarted.future;
      if (insertFirst) {
        await writer.appendLocalPlaylistEntries(
            localWatchLaterId, [first.copyWith(musicMetadata: null)]);
      } else {
        await writer.deleteUserPlaylistVideo(localWatchLaterId, first.videoId);
      }
      paused.release.complete();

      expect(await saving, 1);
      final saved = writer.getLocalPlaylists().single.videos.single;
      expect(saved.videoId, first.videoId);
      expect(saved.musicMetadata?.toJson(), first.musicMetadata!.toJson());
      await RecommendationService.flushPending();
      expect(events.map((event) => event['type']),
          insertFirst ? isEmpty : ['playlistAdd']);
    });
  }

  test('ambiguous playlist memberships are skipped without editing either copy',
      () async {
    const shared = Playlist(
        title: 'First',
        author: '',
        playlistId: 'local:ambiguous',
        videoCount: 0);
    final other =
        shared.copyWith(title: 'Second', videos: [first], videoCount: 1);
    await db.saveSetting(
        SettingsValue(localPlaylistsSetting, jsonEncode([shared, other])));
    final before = service
        .getLocalPlaylists()
        .where((p) => p.playlistId == shared.playlistId)
        .toList();
    final result = await service.updateLocalPlaylistMemberships(
        first,
        {
          shared.playlistId: true,
          localWatchLaterId: true,
        },
        database: db,
        isCurrent: () => true);
    expect(result.changed, 1);
    expect(result.skipped, 1);
    expect(result.added, {localWatchLaterId});
    final after = service.getLocalPlaylists();
    expect(
        jsonEncode(
            after.where((p) => p.playlistId == shared.playlistId).toList()),
        jsonEncode(before));
    expect(
        after
            .singleWhere((p) => p.playlistId == localWatchLaterId)
            .videos
            .single
            .videoId,
        first.videoId);
  });

  test('collection save preserves order, metadata and deduplicates all songs',
      () async {
    await service.addVideoToPlaylist(localWatchLaterId, first.videoId,
        video: first);
    await MusicLibrarySession(app)
        .saveToPlaylist(localWatchLaterId, [first, second, first]);
    final saved = service.getLocalPlaylists().first.videos;
    expect(
        saved.map((video) => video.videoId), [first.videoId, second.videoId]);
    expect(saved.map((video) => video.musicMetadata?.toJson()),
        [first.musicMetadata!.toJson(), second.musicMetadata!.toJson()]);
  });

  test('creating a local playlist saves the complete collection', () async {
    await MusicLibrarySession(app).createPlaylist('Album', [first, second]);
    final created = service
        .getLocalPlaylists()
        .singleWhere((playlist) => playlist.title == 'Album');
    expect(created.isLocal, isTrue);
    expect(created.videos.map((video) => video.videoId),
        [first.videoId, second.videoId]);
  });

  test('playlist removal rejects remote destinations and stale profiles',
      () async {
    await MusicLibrarySession(app).createPlaylist('Music', [first, second]);
    final originalProfile = db.profileId;
    final playlistId = service
        .getLocalPlaylists()
        .singleWhere((playlist) => playlist.title == 'Music')
        .playlistId;
    final session = MusicLibrarySession(app);
    await expectLater(
        session.removeFromPlaylist('PLpublic', first), throwsArgumentError);
    final next = await db.createProfile('Another person');
    await db.useProfile(next.id);
    app.profileChanged(next.id);
    await expectLater(
        session.removeFromPlaylist(playlistId, first), throwsStateError);
    expect(service.getLocalPlaylists().single.videos, isEmpty);
    expect(
        service
            .getLocalPlaylists(database: db.forProfile(originalProfile))
            .singleWhere((playlist) => playlist.playlistId == playlistId)
            .videos
            .map((video) => video.videoId),
        [first.videoId, second.videoId]);
  });

  test(
      'collection downloads retain track order and metadata as unique audio jobs',
      () async {
    await db.saveSetting(SettingsValue(useSponsorBlockSettingName, 'true'));
    final downloads = _Downloads();
    const policy = MusicOfflinePolicy(
        quality: MusicOfflineQuality.balanced, wifiOnly: true);
    final count = await MusicLibrarySession(app)
        .download(downloads, [first, second, first], policy: policy);
    expect(count, 2);
    expect(downloads.destinationRequests, 1);
    expect(downloads.calls.map((call) => call.id),
        [first.videoId, second.videoId]);
    expect(downloads.calls.every((call) => call.audioOnly), isTrue);
    expect(downloads.calls.map((call) => call.quality),
        everyElement(highestAudioDownloadQuality));
    expect(
        downloads.calls.map((call) => call.musicPolicy), everyElement(policy));
    expect(downloads.calls.map((call) => call.container), everyElement(isNull));
    expect(downloads.calls.map((call) => call.video), [first, second]);
  });

  test('cancelling the Music folder picker stops the entire collection',
      () async {
    final downloads = _Downloads(destinationReady: false);
    expect(
        await MusicLibrarySession(app).download(downloads, [first, second]), 0);
    expect(downloads.destinationRequests, 1);
    expect(downloads.calls, isEmpty);
  });

  test('a single selected download rechecks its source after folder access',
      () async {
    final picker = Completer<bool>();
    final downloads = _Downloads(destinationPicker: picker.future);
    var current = true;
    final result = MusicLibrarySession(app)
        .download(downloads, [first], canStart: () => current);
    expect(downloads.destinationRequests, 1);
    expect(downloads.calls, isEmpty);
    current = false;
    picker.complete(true);
    expect(await result, 0);
    expect(downloads.calls, isEmpty);
  });

  test(
    'profile switch prevents a pending save from writing a partial batch',
    () async {
      final originalProfile = db.profileId;
      final paused = _PausedLibrary();
      service = paused;
      final saving = MusicLibrarySession(
        app,
      ).saveToPlaylist(localWatchLaterId, [first, second]);
      final failed = expectLater(saving, throwsStateError);
      await paused.appendStarted.future;
      final next = await db.createProfile('Another person');
      await db.useProfile(next.id);
      app.profileChanged(next.id);
      paused.release.complete();
      await failed;
      expect(service.getLocalPlaylists().first.videos, isEmpty);
      expect(
        service
            .getLocalPlaylists(database: db.forProfile(originalProfile))
            .first
            .videos,
        isEmpty,
      );
    },
  );

  Future<void> show(WidgetTester tester,
      {bool compact = false, Widget? body}) async {
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        if (settings != null)
          BlocProvider<SettingsCubit>.value(value: settings!),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: body ??
              MusicLibraryActions(
                  videos: const [first, second], compact: compact),
        ),
      ),
    ));
  }

  Future<void> saveDownloadAccount(WidgetTester tester) async {
    await tester.runAsync(() => db.upsertServer(downloadAccount));
  }

  Widget songRow(Video video,
          {Future<void> Function()? onPlay,
          VoidCallback? onMenuDone,
          MusicSongRecommendation? recommendation,
          PlaylistReference? recommendationSource}) =>
      Builder(
        builder: (context) => ListTile(
          key: const ValueKey('song-long-press-row'),
          title: Text(video.musicMetadata!.title),
          onTap: onPlay ?? () => MusicScreen.playTracks(context, [video]),
          onLongPress: () async {
            await MusicLibraryActions.showSongMenu(context, video,
                onPlay: onPlay,
                recommendation: recommendation,
                recommendationSource: recommendationSource);
            onMenuDone?.call();
          },
          trailing: MusicLibraryActions(
              videos: [video], recommendationSource: recommendationSource),
        ),
      );

  Future<_PlaybackPlayer> showSongActions(WidgetTester tester,
      {PlayerState? initial,
      Widget Function(_PlaybackPlayer player)? body}) async {
    settings = TestSettingsCubit(SettingsState.init(), app);
    final current =
        player = _PlaybackPlayer(initial ?? PlayerState.init(null), settings!);
    await show(tester,
        body: BlocProvider<PlayerCubit>.value(
          value: current,
          child: body?.call(current) ?? songRow(first),
        ));
    await tester.pumpAndSettle();
    return current;
  }

  Future<void> openSongMenu(WidgetTester tester) async {
    await tester.longPress(find.byKey(const ValueKey('song-long-press-row')));
    await tester.pumpAndSettle();
  }

  testWidgets('both catalog song menus choose an instance for the clicked row',
      (tester) async {
    const alternate = Server(url: 'https://music-alternate.example');
    const track = MusicTrack(
        videoId: 'firstsong01',
        title: 'First song',
        artists: ['Artist'],
        isListed: true);
    final song = track.toVideo();
    final mounted = song.copyWith(queueEntryId: 'existing-occurrence');
    final row = ValueNotifier(song);
    addTearDown(row.dispose);
    final current = await showSongActions(tester,
        initial: PlayerState.init(null).copyWith(
            currentlyPlaying: mounted,
            videos: [mounted],
            isAudio: true,
            isHidden: false),
        body: (_) => ValueListenableBuilder(
            valueListenable: row, builder: (_, latest, __) => songRow(latest)));
    current.instanceChoices = [alternate];

    Future<void> selectInstance() async {
      final action = find.text('Play on another instance…');
      expect(action, findsOneWidget);
      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.tap(find.text(alternate.url));
      await tester.pumpAndSettle();
    }

    await openSongMenu(tester);
    await selectInstance();
    await tester.tap(find.byTooltip('Music actions'));
    await tester.pumpAndSettle();
    row.value = track.toVideo();
    await tester.pump();
    await selectInstance();
    expect(current.browsedInstances, [
      (song, alternate, true),
      (song, alternate, true),
    ]);
    expect(current.activeInstances, isEmpty);
  });

  testWidgets('a TV song opens its player on the chosen instance',
      (tester) async {
    app_globals.isTv = true;
    app_globals.darkColorScheme = ColorScheme.fromSeed(
        seedColor: Colors.blue, brightness: Brightness.dark);
    const selected =
        Server(id: 'tv-current', url: 'https://music-home.example');
    const alternate =
        Server(id: 'tv-alternate', url: 'https://music-alternate.example');
    await tester.runAsync(() async {
      await db.useServer(selected);
      await db.upsertServer(alternate);
      await db.saveSetting(
          SettingsValue(musicRememberQueueAfterRestartSettingName, 'false'));
    });
    const session = MethodChannel('com.ryanheise.audio_session');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(session, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(session, null));
    final previousDecoder = JustAudioPlatform.instance;
    final decoder = _PreviewPlatform()..release.complete();
    JustAudioPlatform.instance = decoder;
    addTearDown(() => JustAudioPlatform.instance = previousDecoder);
    final song = first.copyWith(isListed: true);
    final requests = <String>[];
    final client = MockClient((request) async {
      const headers = {'content-type': 'application/json'};
      if (request.url.path != '/api/v1/videos/${song.videoId}') {
        return http.Response('[]', 200, request: request, headers: headers);
      }
      final origin = request.url.origin;
      requests.add(origin);
      final metadata =
          song.copyWith(lengthSeconds: 15, hlsUrl: '$origin/index.m3u8');
      return http.Response(jsonEncode(metadata.toJson()), 200,
          request: request, headers: headers);
    });
    addTearDown(client.close);
    service = Service(httpClient: client);
    final origin = await showSongActions(tester,
        body: (_) => Column(children: [
              songRow(song),
              const SuspendedMusicControls(),
            ]));
    origin.instanceChoices = [alternate];

    await openSongMenu(tester);
    await tester.tap(find.text('Play on another instance…'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text(alternate.url));
      await tester.pump();
      for (var frame = 0;
          frame < 30 && find.byType(MusicPlayer).evaluate().isEmpty;
          frame++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump(const Duration(milliseconds: 100));
      }

      final surface = find.byType(MusicPlayer);
      expect(surface, findsOneWidget);
      final surfaceContext = tester.element(surface);
      final navigator = Navigator.of(surfaceContext);
      final mounted = surfaceContext.read<PlayerCubit>();
      expect(mounted, isNot(same(origin)));
      expect(mounted.state.currentlyPlaying?.videoId, song.videoId);
      expect(requests, [alternate.url]);
      expect(origin.browsedInstances, isEmpty);
      navigator.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(origin.suspendedMusicSession?.currentId, song.videoId);
      expect(find.byKey(const ValueKey('suspended-music')), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await PlaybackSessionPersistence.pendingWrites
          .timeout(const Duration(seconds: 2));
    });
  });

  testWidgets('a remote catalog song has no ringtone action', (tester) async {
    await showSongActions(tester);
    await openSongMenu(tester);
    expect(find.text('Share song link'), findsOneWidget);
    expect(find.text('Set as ringtone'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a catalog song shares a watch link from its row menu',
      (tester) async {
    const server = Server(url: 'https://selected.example/invidious/');
    await tester.runAsync(() => db.useServer(server));
    const shareChannel = MethodChannel('dev.fluttercommunity.plus/share');
    final messenger = tester.binding.defaultBinaryMessenger;
    final shared = <MethodCall>[];
    messenger.setMockMethodCallHandler(shareChannel, (call) async {
      shared.add(call);
      return 'dev.fluttercommunity.plus/share/unavailable';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(shareChannel, null));

    await showSongActions(tester);
    await openSongMenu(tester);
    expect(find.text('Share audio file'), findsNothing);
    await tester.tap(find.text('Share song link'));
    await tester.pumpAndSettle();
    expect(find.text('Share Invidious link'), findsOneWidget);
    expect(find.text('Share YouTube link'), findsOneWidget);
    expect(find.text('Add timestamp'), findsNothing);
    expect(shared, isEmpty);

    await tester.tap(find.text('Share Invidious link'));
    await tester.pumpAndSettle();
    expect(shared.single.arguments, {
      'text': 'https://selected.example/invidious/watch?v=${first.videoId}',
    });
  });

  for (final cached in [false, true]) {
    testWidgets('song hold respects pinned offline playback: $cached',
        (tester) async {
      app.useServer(const Server(url: 'https://music.example'));
      final song = cached
          ? first.copyWith(
              playbackSourceId: CachedMusicPlayback('a' * 64, 'b' * 64))
          : first;
      await showSongActions(tester, body: (_) => songRow(song));
      await openSongMenu(tester);

      for (final action in ['play', 'play-next', 'add-to-queue']) {
        expect(find.byKey(ValueKey('music-song-$action')), findsOneWidget);
      }
      final available = cached ? findsNothing : findsOneWidget;
      expect(find.byKey(const ValueKey('music-song-start-mix')), available);
      expect(find.text('Preview song'), available);
      expect(find.text('Start related radio'), available);
    });
  }

  testWidgets('a noncatalog song row cannot share a watch link',
      (tester) async {
    final song = first.copyWith(videoId: 'unverified-catalog-recording');
    await showSongActions(tester, body: (_) => songRow(song));
    await openSongMenu(tester);

    expect(find.text('Play'), findsOneWidget);
    expect(find.text('Share song link'), findsNothing);
    expect(find.text('Share audio file'), findsNothing);
  });

  testWidgets(
      'download sharing offers both actions and rechecks a removed file',
      (tester) async {
    final saved = DownloadedVideo(
        videoId: first.videoId,
        title: first.title ?? 'Saved file',
        profileId: db.profileId,
        lengthSeconds: 60,
        quality: 'best',
        downloadComplete: true,
        audioOnly: true,
        musicMetadata: first.musicMetadata);
    DownloadedVideo? current = saved;
    var resolutions = 0;
    await showSongActions(tester,
        body: (_) => Builder(builder: (context) {
              return TextButton(
                  onPressed: () => MusicLibraryActions.showSongMenu(
                          context, first, downloads: [saved],
                          resolveDownload: () {
                        resolutions++;
                        return current;
                      }),
                  child: const Text('Song actions'));
            }));
    await tester.tap(find.text('Song actions'));
    await tester.pumpAndSettle();
    expect(find.text('Share song link'), findsOneWidget);
    expect(find.text('Share audio file'), findsOneWidget);

    current = null;
    final beforeSelection = resolutions;
    await tester.tap(find.text('Share audio file'));
    await tester.pumpAndSettle();
    expect(resolutions, beforeSelection + 1);
    expect(find.text('Share Invidious link'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
      'sharing a managed song and setting its ringtone use the same file',
      (tester) async {
    const folder =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic';
    const uri = '$folder/document/primary%3AMusic%2Fsong.m4a';
    final saved = DownloadedVideo(
        videoId: first.videoId,
        title: 'Saved song',
        profileId: db.profileId,
        lengthSeconds: 60,
        quality: 'best',
        downloadComplete: true,
        audioOnly: true,
        musicFormat: MusicDownloadFormat.m4a,
        musicMetadata: first.musicMetadata,
        storageUri: uri,
        folderUri: folder);
    await tester.runAsync(() => db.upsertDownload(saved));

    const storageChannel = MethodChannel('videre/download_storage');
    const linkChannel = MethodChannel('dev.fluttercommunity.plus/share');
    final messenger = tester.binding.defaultBinaryMessenger;
    final files = <MethodCall>[];
    final links = <MethodCall>[];
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      files.add(call);
      return call.method == 'setMusicRingtone' ? 'set' : true;
    });
    messenger.setMockMethodCallHandler(linkChannel, (call) async {
      links.add(call);
      return 'dev.fluttercommunity.plus/share/unavailable';
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(storageChannel, null);
      messenger.setMockMethodCallHandler(linkChannel, null);
    });

    await showSongActions(tester,
        body: (_) => Builder(builder: (context) {
              return Column(mainAxisSize: MainAxisSize.min, children: [
                TextButton(
                    onPressed: () => MusicLibraryActions.showSongMenu(
                        context, first,
                        downloads: [saved],
                        resolveDownload: () =>
                            db.getDownloadByVideoId(saved.videoId)),
                    child: const Text('Song actions')),
                MusicLibraryActions(
                    videos: [first.copyWith(downloadPlaybackOnly: true)]),
              ]);
            }));
    await tester.tap(find.text('Song actions'));
    await tester.pumpAndSettle();
    expect(find.text('Set as ringtone'), findsOneWidget);
    await tester.tap(find.text('Share audio file'));
    await tester.pumpAndSettle();

    final call = files.singleWhere((call) => call.method == 'shareMusicFile');
    expect(
        call.arguments,
        allOf(
          containsPair('profileId', saved.profileId),
          containsPair('videoId', first.videoId),
          containsPair('uri', uri),
          containsPair('folderUri', folder),
          containsPair('mime', 'audio/mp4'),
        ));
    expect(links, isEmpty);
    expect(find.text('Share Invidious link'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);

    await tester.tap(find.byTooltip('Music actions'));
    await tester.pumpAndSettle();
    final ringtoneAction = find.ancestor(
      of: find.text('Set as ringtone'),
      matching: find.byWidgetPredicate((widget) => widget is PopupMenuItem),
    );
    await tester.ensureVisible(ringtoneAction);
    await tester.pumpAndSettle();
    expect(ringtoneAction.hitTestable(), findsOneWidget);
    await tester.tap(ringtoneAction.hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('Phone ringtone updated.'), findsOneWidget);
    final ringtone =
        files.singleWhere((call) => call.method == 'setMusicRingtone');
    expect(ringtone.arguments, {
      ...call.arguments as Map,
      'title': saved.title,
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  PlayerState playingPlaylist() => PlayerState.init(null).copyWith(
        isAudio: true,
        isHidden: false,
        isPlaying: true,
        currentlyPlaying: first,
        videos: [first, second],
        playQueue: ListQueue.of([second.videoId]),
        position: const Duration(seconds: 37),
      );

  PlayerState mountedRadioPlaylist({bool playing = true}) {
    final mounted = first.copyWith(
      queueEntryId: '${first.videoId}#1',
      playbackSourceId: Object(),
      lengthSeconds: 120,
    );
    return playingPlaylist().copyWith(
      isPlaying: playing,
      isMini: false,
      currentlyPlaying: mounted,
      videos: [first, mounted, second],
      playedVideos: [playbackQueueId(first)],
      mediaEvent: const MediaEvent(state: MediaState.ready),
    );
  }

  _SongOperationCatalog useSongOperationCatalog() {
    final previous = musicCatalogService;
    final next = _SongOperationCatalog();
    musicCatalogService = next;
    addTearDown(() => musicCatalogService = previous);
    return next;
  }

  testWidgets(
      'a regular song mix cannot follow a Music override change while its menu is open',
      (tester) async {
    const global =
        Server(url: 'https://default.example', id: 'default', inUse: true);
    const original = Server(url: 'https://first.example', id: 'first-music');
    const updated = Server(url: 'https://second.example', id: 'next-music');
    Future<void> choose(Server server) => InstanceActivityPreferences.save(
        db,
        InstanceActivity.music,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(server)));
    await tester.runAsync(() async {
      for (final server in [global, original, updated]) {
        await db.upsertServer(server);
      }
      await choose(original);
    });
    app.useServer(global);
    final catalog = useSongOperationCatalog();
    settings = TestSettingsCubit(SettingsState.init(), app);
    final current = _ChartPlayer(PlayerState.init(null), settings!);
    player = current;
    await show(tester,
        body: BlocProvider<PlayerCubit>.value(
            value: current, child: songRow(first.copyWith(isListed: true))));
    await openSongMenu(tester);
    final mix = find.byKey(const ValueKey('music-song-start-mix'));
    expect(mix, findsOneWidget);
    await tester.runAsync(() => choose(updated));
    expect(app.state.server, global);
    expect(
        InstanceActivityPreferences.resolvePrimary(
                db, InstanceActivity.music, app.state.server)
            ?.accountId,
        updated.accountId);
    catalog.related.complete(const []);
    await tester.tap(mix);
    await tester.pumpAndSettle();
    expect(current.mixes, isEmpty);
    expect(catalog.seeds, isNull);

    await openSongMenu(tester);
    await tester.tap(mix);
    await tester.pumpAndSettle();
    expect(current.mixes, [(first.videoId, null, 'Mix from First song')]);
    expect(catalog.seeds, [first.videoId]);
  });

  group('chart song hold', () {
    MusicTrack chartRecording(String videoId, {String title = 'First song'}) =>
        MusicTrack(
            videoId: videoId,
            title: title,
            artists: const ['Artist'],
            uploaderName: 'Artist - Topic',
            isArtTrack: true,
            isListed: true,
            verifiedRecordingPublisher: true,
            hasChartAudioSource: true);
    final song = chartRecording(first.videoId);
    final chartSongs = [
      song,
      chartRecording(second.videoId, title: 'Second song'),
      chartRecording('thirdsong03', title: 'Third song'),
    ];
    final row = find.byKey(const ValueKey('music-ranked-chart-5'));
    final mix = find.byKey(const ValueKey('music-song-start-mix'));
    late _ChartCatalog catalog;
    late _ChartPlayer current;

    setUp(() {
      final previous = musicCatalogService;
      catalog = _ChartCatalog()..candidates = [song];
      musicCatalogService = catalog;
      addTearDown(() => musicCatalogService = previous);
    });

    Future<void> display(WidgetTester tester,
        {Video? recording,
        bool globalServer = true,
        int count = 1,
        bool supplement = false,
        bool open = false,
        bool Function()? isCurrent}) async {
      if (globalServer) {
        app.useServer(const Server(url: 'https://music.example'));
      }
      settings = TestSettingsCubit(SettingsState.init(), app);
      current = _ChartPlayer(PlayerState.init(null), settings!);
      player = current;
      final direct = recording != null;
      final selection = MusicChartSelection();
      MusicRankedChartRows section(int start, int end, {bool linked = false}) =>
          MusicRankedChartRows(
            entries: [
              for (var i = start; i < end; i++)
                MusicChartEntry(
                    rank: i + 5,
                    title: chartSongs[i].title,
                    artist: 'Artist',
                    id: linked ? chartSongs[i].videoId : 'external-$i'),
            ],
            database: db,
            profileId: db.profileId,
            chartId: linked
                ? 'youtube:US'
                : start == 0
                    ? 'spotify:US'
                    : 'appleMusic:US',
            title: start == 0 ? 'Top 50' : 'Apple Music',
            isCurrent: isCurrent ?? () => true,
            selection: selection,
            catalogRecordings: {
              if (linked)
                for (var i = start; i < end; i++)
                  chartSongs[i].videoId:
                      i == 0 ? recording! : chartSongs[i].toVideo(),
            },
            sliver: true,
          );
      final rows = section(0, count, linked: direct);
      final nested = GlobalKey<NavigatorState>();
      await show(tester,
          body: BlocProvider<PlayerCubit>.value(
              value: current,
              child: open
                  ? Navigator(
                      key: nested,
                      onGenerateRoute: (_) => MaterialPageRoute<void>(
                          builder: (_) => const SizedBox.shrink()))
                  : CustomScrollView(slivers: [rows])));
      if (open) {
        unawaited(nested.currentState!.push(MaterialPageRoute<void>(
            builder: (_) => MusicRankedChartPage(
                attribution: 'Top 50',
                market: 'US',
                rows: rows,
                appleRows:
                    supplement ? section(count, chartSongs.length) : null))));
        await tester.pumpAndSettle();
      }
    }

    void expectRootPopup(WidgetTester tester) {
      final context = tester.element(row);
      final root = Navigator.of(context, rootNavigator: true);
      expect(ModalRoute.of(context)!.isCurrent, isTrue);
      expect(Navigator.of(context), isNot(same(root)));
      expect(Navigator.of(tester.element(mix)), same(root));
    }

    void expectIdle() {
      expect(current.calls, isEmpty);
      expect(current.resultSongs, isEmpty);
      expect(current.state.currentlyPlaying, isNull);
      expect(current.mixes, isEmpty);
      expect(catalog.seeds, isNull);
    }

    for (final open in [false, true]) {
      for (final direct in [false, true]) {
        testWidgets(
            '${open ? 'Open chart' : 'Music Home'} offers normal actions and seeds a mix from the ${direct ? 'linked' : 'matched'} song',
            (tester) async {
          if (!open && !direct) catalog.pending = Completer<void>();
          await display(tester,
              open: open, recording: direct ? song.toVideo() : null);
          final revision = current.musicSelectionRequestRevision;
          if (open && !direct) {
            await tester.pumpAndSettle();
            await tester
                .longPress(find.byTooltip('YouTube Music · Official audio'));
          } else {
            await tester.longPress(find.text(song.title));
          }
          if (catalog.pending case final pending?) {
            await tester.pump();
            expect(find.byType(CircularProgressIndicator), findsOneWidget);
            expect(mix, findsNothing);
            expectIdle();
            pending.complete();
          }
          await tester.pumpAndSettle();
          expectIdle();
          expect(mix, findsOneWidget);
          expect(current.musicSelectionRequestRevision, revision);
          if (open) expectRootPopup(tester);
          for (final action in ['play', 'play-next', 'add-to-queue']) {
            expect(find.byKey(ValueKey('music-song-$action')), findsOneWidget);
          }
          expect(find.text('Preview song'), findsOneWidget);
          expect(find.text('Start related radio'), findsOneWidget);
          expect(catalog.searches, direct ? isEmpty : isNotEmpty);

          catalog.related.complete(const []);
          await tester.ensureVisible(mix);
          await tester.tap(mix);
          await tester.pumpAndSettle();
          expect(current.mixes, [(song.videoId, null, 'Mix from First song')]);
          expect(catalog.seeds, [song.videoId]);
          expect(current.calls, isEmpty);
          expect(current.resultSongs, isEmpty);
        });
      }
    }

    for (final action in ['Retry', 'Other versions']) {
      testWidgets(
          '$action after a missing match reopens actions without playing',
          (tester) async {
        catalog.candidates = const [];
        await display(tester);
        await tester.longPress(row);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('music-chart-recovery-5')),
            findsOneWidget);
        expect(mix, findsNothing);
        expectIdle();

        catalog.candidates = [song];
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
        if (action == 'Other versions') {
          final choice = find.descendant(
              of: find.byType(AlertDialog), matching: find.byType(ListTile));
          await tester.tap(choice);
          await tester.pumpAndSettle();
        }
        expect(mix, findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(mix, findsNothing);
        expectIdle();
      });
    }

    group('Select song', () {
      final next = find.byKey(const ValueKey('music-ranked-chart-6'));
      final third = find.byKey(const ValueKey('music-ranked-chart-7'));
      final bar = find.byType(MusicSongSelectionBar);
      final close = find.descendant(of: bar, matching: find.byTooltip('Close'));

      Future<void> selectFirst(WidgetTester tester,
          {bool direct = false, int count = 2, bool supplement = false}) async {
        catalog.candidates = chartSongs;
        await display(tester,
            recording: direct ? song.toVideo() : null,
            open: direct,
            count: count,
            supplement: supplement);
        await tester.longPress(row);
        await tester.pumpAndSettle();
        expect(bar, findsNothing);
        expect(mix, findsOneWidget);
        await tester.tap(find.text('Select song'));
        await tester.pumpAndSettle();
        expect(mix, findsNothing);
        expect(find.text('1 selected'), findsOneWidget);
        expect(
            tester.widget<MusicSongSelectionBar>(bar).selected.single.videoId,
            song.videoId);
        expectIdle();
      }

      bool? checked(WidgetTester tester, Finder target) => tester
          .widget<Checkbox>(
              find.descendant(of: target, matching: find.byType(Checkbox)))
          .value;

      for (final direct in [false, true]) {
        testWidgets(
            'selects both ${direct ? 'linked' : 'matched'} rows without playing and restores actions',
            (tester) async {
          await selectFirst(tester, direct: direct);
          expect(checked(tester, row), isTrue);
          expect(checked(tester, next), isFalse);
          await tester.tap(next);
          await tester.pumpAndSettle();
          expect(find.text('2 selected'), findsOneWidget);
          expect(checked(tester, next), isTrue);
          final selection = tester.widget<MusicSongSelectionBar>(bar);
          expect(selection.selected.map((video) => video.videoId),
              [song.videoId, second.videoId]);
          expect(selection.isCurrent(), isTrue);
          expectIdle();

          if (direct) {
            await tester.tap(close);
          } else {
            await tester.binding.handlePopRoute();
          }
          await tester.pumpAndSettle();
          expect(bar, findsNothing);
          expect(find.byType(Checkbox), findsNothing);
          expect(selection.isCurrent(), isFalse);
          await tester.longPress(next);
          await tester.pumpAndSettle();
          expect(mix, findsOneWidget);
          expect(find.text('Select song'), findsOneWidget);
          expectIdle();
        });
      }

      testWidgets('Select all includes prelinked public chart songs',
          (tester) async {
        await selectFirst(tester, direct: true, count: 3);
        expect(
            tester.widget<MusicSongSelectionBar>(bar).onToggleAll, isNotNull);
        await tester.tap(find.byTooltip('Select all'));
        await tester.pumpAndSettle();
        expect(
            tester
                .widget<MusicSongSelectionBar>(bar)
                .selected
                .map((v) => v.videoId),
            chartSongs.map((song) => song.videoId));
        expect(catalog.searches, isEmpty);
        expectIdle();
      });

      for (final uncheck in [false, true]) {
        testWidgets(
            uncheck
                ? 'unchecking a song preserves another pending selection'
                : 'rapid selection resolves both pending rows without playing',
            (tester) async {
          final owner = Object();
          final request = Object();
          MusicStartupPriority.begin(owner, request);
          try {
            await selectFirst(tester, count: 3);
            if (uncheck) {
              await tester.tap(next);
              await tester.pumpAndSettle();
              expect(find.text('2 selected'), findsOneWidget);
            }

            final waiting = catalog.pending = Completer<void>();
            await tester.tap(uncheck ? third : next);
            await tester.pump();
            expect(catalog.searches.last,
                uncheck ? 'Third song Artist' : 'Second song Artist');
            await tester.tap(uncheck ? row : third);
            await tester.pump();
            waiting.complete();
            await tester.pumpAndSettle();

            expect(checked(tester, row), !uncheck);
            expect(checked(tester, next), isTrue);
            expect(checked(tester, third), isTrue);
            expect(
                tester
                    .widget<MusicSongSelectionBar>(bar)
                    .selected
                    .map((v) => v.videoId),
                chartSongs.skip(uncheck ? 1 : 0).map((song) => song.videoId));
            expectIdle();
          } finally {
            MusicStartupPriority.end(owner, request);
          }
        });
      }

      testWidgets(
          'Open chart selection prevents playback in a supplemental section',
          (tester) async {
        await selectFirst(tester, direct: true, supplement: true);
        expect(find.byKey(const ValueKey('music-chart-apple-section')),
            findsOneWidget);
        await tester.tap(third);
        await tester.pumpAndSettle();
        expectIdle();
        expect(bar, findsOneWidget);
        expect(mix, findsNothing);
      });

      for (final closeEarly in [false, true]) {
        testWidgets(
            'rapid supplemental taps preserve the new section selection (close early: $closeEarly)',
            (tester) async {
          final owner = Object();
          final request = Object();
          MusicStartupPriority.begin(owner, request);
          try {
            await selectFirst(tester, direct: true, count: 1, supplement: true);
            final firstMatch = Completer<void>();
            final lastMatch = Completer<void>();
            catalog.pendingSearches.addAll({
              'Second song Artist': firstMatch,
              'Third song Artist': lastMatch,
            });
            await tester.tap(next);
            await tester.pump();
            await tester.tap(third);
            await tester.pump();
            expect(find.byType(CircularProgressIndicator), findsNWidgets(2));
            firstMatch.complete();
            await tester.pump();
            await tester.pump();
            expect(
                tester
                    .widget<MusicSongSelectionBar>(bar)
                    .selected
                    .single
                    .videoId,
                second.videoId);
            expect(checked(tester, next), isTrue);
            if (closeEarly) {
              await tester.tap(close);
              await tester.pump();
            }
            lastMatch.complete();
            await tester.pumpAndSettle();
            if (closeEarly) {
              expect(bar, findsNothing);
              expect(find.byType(Checkbox), findsNothing);
            } else {
              expect(checked(tester, next), isTrue);
              expect(checked(tester, third), isTrue);
              expect(
                  tester
                      .widget<MusicSongSelectionBar>(bar)
                      .selected
                      .map((v) => v.videoId),
                  [second.videoId, chartSongs.last.videoId]);
            }
            expectIdle();
          } finally {
            MusicStartupPriority.end(owner, request);
          }
        });
      }

      testWidgets('closing selection drops a pending second match',
          (tester) async {
        final owner = Object();
        final request = Object();
        MusicStartupPriority.begin(owner, request);
        try {
          await selectFirst(tester);
          final waiting = catalog.pending = Completer<void>();
          await tester.tap(next);
          await tester.pump();
          expect(catalog.searches, contains('Second song Artist'));
          await tester.tap(close);
          await tester.pump();
          waiting.complete();
          await tester.pumpAndSettle();
          expect(bar, findsNothing);
          expect(find.byType(Checkbox), findsNothing);
          expect(mix, findsNothing);
          expectIdle();
        } finally {
          MusicStartupPriority.end(owner, request);
        }
      });
    });

    group('metadata only', () {
      MusicTrack metadata({
        String title = 'First song',
        String artist = 'Artist',
        bool verified = true,
        bool artTrack = false,
        bool? listed = true,
        bool filtered = false,
        WatchVideoAccount? source,
      }) =>
          MusicTrack(
              videoId: first.videoId,
              title: title,
              artists: [artist],
              uploaderName: artTrack ? '$artist - Topic' : artist,
              verifiedRecordingPublisher: verified,
              isArtTrack: artTrack,
              isListed: listed,
              filtered: filtered,
              watchSource: source);

      final play = find.byKey(const ValueKey('music-song-play'));
      final recovery = find.byKey(const ValueKey('music-chart-recovery-5'));
      late List<String> probes;
      late MusicRecommendationPlayability proof;
      Completer<bool?>? pendingProbe;
      bool? playable;

      setUp(() {
        catalog.candidates = [metadata()];
        probes = [];
        pendingProbe = null;
        playable = null;
        proof = MusicRecommendationPlayability.installForTesting(db,
            respectStartupPriority: false, preflight: (video, _, __) async {
          probes.add(video.videoId);
          if (pendingProbe case final pending?) return pending.future;
          return playable;
        });
      });

      Future<void> holdCold(WidgetTester tester) async {
        final owner = Object();
        final request = Object();
        MusicStartupPriority.begin(owner, request);
        try {
          await display(tester);
          expect(catalog.searches, isEmpty);
          await tester.longPress(row);
          await tester.pumpAndSettle();
        } finally {
          MusicStartupPriority.end(owner, request);
        }
      }

      void expectUnprovedMenu(WidgetTester tester) {
        expect(mix, findsOneWidget);
        expect(play, findsOneWidget);
        expect(recovery, findsNothing);
        expectIdle();
        final entry = tester
            .widget<MusicRankedChartRows>(find.byType(MusicRankedChartRows))
            .entries
            .single;
        final result =
            MusicChartPreparation.forProfile(db, db.profileId, catalog)
                .resultFor(entry);
        expect(result?.preferred, isNull);
        expect(result?.directRecordingIds ?? const <String>{}, isEmpty);
        expect(proof.isKnownPlayable(song.toVideo()), isFalse);
      }

      for (final artTrack in [false, true]) {
        testWidgets(
            'a cold hold opens a mix without an audio probe (art track: $artTrack)',
            (tester) async {
          catalog.candidates = [
            metadata(artTrack: artTrack, verified: !artTrack)
          ];
          await holdCold(tester);
          expectUnprovedMenu(tester);
          expect(probes, isEmpty);
          catalog.related.complete(const []);
          await tester.tap(mix);
          await tester.pumpAndSettle();
          expect(catalog.seeds, [song.videoId]);
          expect(current.mixes, [(song.videoId, null, 'Mix from First song')]);
        });
      }

      for (final verified in [false, true]) {
        testWidgets('Play still requires audio admission (playable: $verified)',
            (tester) async {
          await holdCold(tester);
          expectUnprovedMenu(tester);
          expect(probes, isEmpty);
          playable = verified;
          await tester.tap(play);
          await tester.pumpAndSettle();
          expect(probes, contains(song.videoId));
          if (verified) {
            final selected = current.resultSongs.single;
            expect(selected.videoId, song.videoId);
            expect(selected.queueEntryId, startsWith('music-chart:'));
          } else {
            expect(recovery, findsOneWidget);
            expectIdle();
          }
        });
      }

      for (final pending in [false, true]) {
        testWidgets(
            'a hold uses verified metadata while the warm check is ${pending ? 'pending' : 'inconclusive'}',
            (tester) async {
          if (pending) pendingProbe = Completer<bool?>();
          await display(tester);
          await tester.pumpAndSettle();
          expect(probes, [song.videoId]);
          final searches = List.of(catalog.searches);
          try {
            await tester.longPress(row);
            await tester.pump();
            await tester.pump();
            expectUnprovedMenu(tester);
            expect(probes, [song.videoId]);
            expect(catalog.searches, searches);
          } finally {
            pendingProbe?.complete(null);
            await tester.pumpAndSettle();
          }
          expectUnprovedMenu(tester);
        });
      }

      testWidgets('a known unavailable recording stays unavailable',
          (tester) async {
        playable = false;
        await display(tester);
        await tester.pumpAndSettle();
        expect(proof.isKnownUnplayable(song.toVideo()), isTrue);
        await tester.longPress(row);
        await tester.pumpAndSettle();
        expect(mix, findsNothing);
        expect(recovery, findsOneWidget);
        expectIdle();
      });

      final provisional = WatchVideoSelection.bindProvisionalPlaylistMember(
          song.toVideo().copyWith(isListed: null),
          const Server(url: 'https://music.example'));
      testWidgets('a direct provisional playlist ID cannot start a chart mix',
          (tester) async {
        expect(provisional.watchSource?.isProvisionalPlaylistOrigin, isTrue);
        await display(tester, recording: provisional);
        await tester.longPress(row);
        await tester.pumpAndSettle();
        expect(mix, findsNothing);
        expect(play, findsNothing);
        expect(catalog.searches, isEmpty);
        expect(probes, isEmpty);
        expectIdle();
      });

      for (final (reason, candidate) in [
        ('the wrong artist', metadata(artist: 'Another performer')),
        ('a different version', metadata(title: 'First song (Live)')),
        ('an unverified publisher', metadata(verified: false)),
        ('a private upload', metadata(listed: false)),
        ('an unknown listing', metadata(listed: null)),
        (
          'a provisional account source',
          metadata(source: provisional.watchSource)
        ),
        ('a filtered song', metadata(filtered: true)),
      ]) {
        testWidgets('does not open a menu for $reason', (tester) async {
          catalog.candidates = [candidate];
          await holdCold(tester);
          expect(mix, findsNothing);
          expect(play, findsNothing);
          expect(recovery, findsOneWidget);
          expectIdle();
        });
      }

      for (final (reason, error) in [
        ('ambiguous results', const MusicChartRecordingAmbiguous()),
        (
          'an instance refusal',
          InvidiousServiceError('Forbidden', statusCode: 403)
        ),
      ]) {
        testWidgets('does not bypass $reason', (tester) async {
          catalog.error = error;
          await holdCold(tester);
          expect(mix, findsNothing);
          expect(play, findsNothing);
          expect(probes, isEmpty);
          expect(recovery, findsOneWidget);
          expectIdle();
        });
      }
    });

    testWidgets('only explicit Play starts the matched chart occurrence',
        (tester) async {
      await display(tester, open: true);
      await tester.longPress(row);
      await tester.pumpAndSettle();
      expectIdle();
      expectRootPopup(tester);
      await tester.tap(find.byKey(const ValueKey('music-song-play')));
      await tester.pumpAndSettle();
      final selected = current.resultSongs.single;
      expect(selected.videoId, song.videoId);
      expect(selected.queueEntryId, startsWith('music-chart:'));
      expect(current.mixes, isEmpty);
    });

    testWidgets('Play asks before substituting a refreshed recording',
        (tester) async {
      var now = DateTime.utc(2026);
      MusicChartPreparation.installClockForTesting(db, () => now);
      await display(tester);
      await tester.longPress(row);
      await tester.pumpAndSettle();
      expect(mix, findsOneWidget);
      catalog.candidates = [chartRecording(second.videoId)];
      now = now.add(const Duration(hours: 1));

      await tester.tap(find.byKey(const ValueKey('music-song-play')));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AlertDialog, 'Versions'), findsOneWidget);
      expectIdle();
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expectIdle();
    });

    for (final hasMusicInstance in [false, true]) {
      testWidgets(
          'mix availability without a global instance follows the Music override ($hasMusicInstance)',
          (tester) async {
        const music =
            Server(id: 'music-only', url: 'https://music-only.example');
        if (hasMusicInstance) {
          await tester.runAsync(() async {
            await db.upsertServer(music);
            await InstanceActivityPreferences.save(
                db,
                InstanceActivity.music,
                InstanceActivityPreference(
                    primaryChoice:
                        InstanceActivityPreferences.choiceId(music)));
          });
        }
        await display(tester, recording: song.toVideo(), globalServer: false);
        expect(app.state.server, isNull);
        expect(
            InstanceActivityPreferences.resolvePrimary(
                    db, InstanceActivity.music, app.state.server)
                ?.accountId,
            hasMusicInstance ? music.accountId : null);
        await tester.longPress(row);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('music-song-play')), findsOneWidget);
        expect(mix, hasMusicInstance ? findsOneWidget : findsNothing);
        expectIdle();
        if (hasMusicInstance) {
          catalog.related.complete(const []);
          await tester.tap(mix);
          await tester.pumpAndSettle();
          expect(catalog.seeds, [song.videoId]);
        }
      });
    }

    for (final (reason, recording) in [
      ('a different upload', song.toVideo().copyWith(videoId: second.videoId)),
      ('a private upload', song.toVideo().copyWith(isListed: false)),
    ]) {
      testWidgets('rejects a direct chart mapping to $reason', (tester) async {
        await display(tester, recording: recording);
        await tester.longPress(row);
        await tester.pumpAndSettle();
        expect(mix, findsNothing);
        expect(find.byKey(const ValueKey('music-song-play')), findsNothing);
        expect(catalog.searches, isEmpty);
        expectIdle();
      });
    }

    testWidgets('a chart change retires an already open mix action',
        (tester) async {
      var active = true;
      await display(tester, recording: song.toVideo(), isCurrent: () => active);
      await tester.longPress(row);
      await tester.pumpAndSettle();
      expect(mix, findsOneWidget);
      active = false;
      catalog.related.complete(const []);
      await tester.tap(mix);
      await tester.pumpAndSettle();
      expectIdle();
    });

    for (final leaveChart in [true, false]) {
      testWidgets(
          'a late match cannot open actions after ${leaveChart ? 'leaving the chart' : 'a newer selection'}',
          (tester) async {
        var active = true;
        final waiting = catalog.pending = Completer<void>();
        await display(tester, open: true, isCurrent: () => active);
        final revision = current.musicSelectionRequestRevision;
        await tester.longPress(row);
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(catalog.searches, isNotEmpty);
        expect(current.musicSelectionRequestRevision, revision);
        if (leaveChart) {
          active = false;
        } else {
          current.selectionRevision++;
        }
        waiting.complete();
        await tester.pumpAndSettle();
        expect(mix, findsNothing);
        expectIdle();
      });
    }

    testWidgets('held Select on TV opens actions without playing',
        (tester) async {
      app_globals.isTv = true;
      await display(tester, recording: song.toVideo(), open: true);
      Focus.of(tester.element(find.text(song.title))).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(mix, findsOneWidget);
      expectIdle();
    });
  });

  Future<void> openPreview(WidgetTester tester, {bool menuOpen = false}) async {
    if (!menuOpen) await openSongMenu(tester);
    await tester.tap(find.text('Preview song'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> openRadio(WidgetTester tester, {bool menuOpen = false}) async {
    if (!menuOpen) await openSongMenu(tester);
    await tester.tap(find.text('Start related radio'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AlertDialog), findsNothing);
  }

  Future<void> waitForBookmark(
      WidgetTester tester, MusicLibraryService library, String id) {
    return Future.doWhile(() async {
      await tester.pump();
      if (library.savedSong(id) != null) return false;
      await Future<void>.delayed(const Duration(milliseconds: 1));
      return true;
    }).timeout(const Duration(seconds: 5));
  }

  testWidgets('preview Save follows navigation and bookmarks the sample once',
      (tester) async {
    final catalog = useSongOperationCatalog();
    final library = MusicLibraryService.forProfile(db, db.profileId);
    final current = await showSongActions(tester, initial: playingPlaylist());
    await openPreview(tester);
    final seed = catalog.previews.single;
    catalog.related.complete(const [
      MusicTrack(
          videoId: 'secondsong2', title: 'Second sample', artists: ['Artist']),
    ]);
    await tester.pump();

    final save = find.widgetWithText(TextButton, 'Save song');
    final staleSave = tester.widget<TextButton>(save).onPressed!;
    final next = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Next preview');
    tester.widget<IconButton>(next).onPressed!();
    staleSave();
    await tester.pump();
    staleSave();
    expect(find.text('Second sample'), findsOneWidget);
    expect(library.entries, isEmpty);
    expect(seed.observer.isCurrent(), isFalse);
    final observer = catalog.previews.last.observer;

    await tester.runAsync(() async {
      var changes = 0;
      void onChange() => changes++;

      library.changes.addListener(onChange);
      try {
        await tester.tap(save);
        await tester.tap(save);
        await waitForBookmark(tester, library, second.videoId);
        expect(changes, 1);
      } finally {
        library.changes.removeListener(onChange);
      }
    });
    await tester.pump();
    expect(library.savedSong(second.videoId)?.title, 'Second sample');
    expect(library.entries, hasLength(1));
    expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Saved'))
            .onPressed,
        isNull);
    expect(observer.isCurrent(), isTrue);
    expect(current.state.currentlyPlaying, first);
    expect(current.state.playQueue.toList(), [second.videoId]);
    expect(current.calls, isEmpty);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(observer.isCurrent(), isFalse);
  });

  testWidgets('saving keeps the preview current after its discovery row leaves',
      (tester) async {
    final catalog = useSongOperationCatalog();
    final library = MusicLibraryService.forProfile(db, db.profileId);
    bool visible() => library.savedSong(first.videoId) == null;
    await showSongActions(tester,
        body: (_) => ListenableBuilder(
            listenable: library.changes,
            builder: (context, _) => visible()
                ? songRow(first,
                    recommendation: MusicSongRecommendation(
                        reason: 'Related artist',
                        onFeedback: (_) {},
                        isCurrent: visible))
                : const SizedBox.shrink()));
    await openPreview(tester);
    final observer = catalog.previews.single.observer;

    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(TextButton, 'Save song'));
      await waitForBookmark(tester, library, first.videoId);
    });
    await tester.pump();
    expect(find.byKey(const ValueKey('song-long-press-row')), findsNothing);
    expect(find.widgetWithText(TextButton, 'Saved'), findsOneWidget);
    expect(observer.isCurrent(), isTrue);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(observer.isCurrent(), isFalse);
  });

  testWidgets('a preview save error leaves Save available and preview current',
      (tester) async {
    final catalog = useSongOperationCatalog();
    const invalid = Video(
        videoId: 'firstsong01',
        title: 'First song',
        musicMetadata: MusicMetadata(title: ' ', artist: 'Artist'));
    await showSongActions(tester, body: (_) => songRow(invalid));
    await openPreview(tester);

    final save = find.widgetWithText(TextButton, 'Save song');
    await tester.tap(save);
    await tester.pump();
    expect(find.text('Could not update your music library. Try again.'),
        findsOneWidget);
    expect(tester.widget<TextButton>(save).onPressed, isNotNull);
    expect(MusicLibraryService.forProfile(db, db.profileId).entries, isEmpty);
    expect(catalog.previews.single.observer.isCurrent(), isTrue);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets('a stale preview cannot save into either profile',
      (tester) async {
    final catalog = useSongOperationCatalog();
    final original = db.profileId;
    final next =
        (await tester.runAsync(() => db.createProfile('Another person')))!;
    await showSongActions(tester);
    await openPreview(tester);
    final staleSave = tester
        .widget<TextButton>(find.widgetWithText(TextButton, 'Save song'))
        .onPressed!;

    await tester.runAsync(() async {
      await db.useProfile(next.id);
      app.profileChanged(next.id);
      staleSave();
    });
    await tester.pumpAndSettle();
    expect(MusicLibraryService.forProfile(db, original).entries, isEmpty);
    expect(MusicLibraryService.forProfile(db, next.id).entries, isEmpty);
    expect(catalog.previews.single.observer.isCurrent(), isFalse);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('Back cancels a loading preview and preserves the active queue',
      (tester) async {
    final catalog = useSongOperationCatalog();
    final current = await showSongActions(tester, initial: playingPlaylist());
    await openPreview(tester);
    final request = catalog.previews.single;
    expect(request.observer.isCurrent(), isTrue);
    expect(catalog.radioIsCurrent!(), isTrue);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(request.observer.isCurrent(), isFalse);
    expect(catalog.radioIsCurrent!(), isFalse);
    request.result.complete(
        const MusicTrack(videoId: 'firstsong01', title: 'First song'));
    catalog.related.complete(
        const [MusicTrack(videoId: 'secondsong2', title: 'Second song')]);
    await tester.pumpAndSettle();
    expect(current.state.currentlyPlaying, first);
    expect(current.state.playQueue.toList(), [second.videoId]);
    expect(current.state.position, const Duration(seconds: 37));
    expect(current.state.isPlaying, isTrue);
    expect(current.calls, isEmpty);
  });

  testWidgets('preview swipes and buttons supersede stale song requests',
      (tester) async {
    final catalog = useSongOperationCatalog();
    final current = await showSongActions(tester, initial: playingPlaylist());
    final laterProof = Completer<bool?>();
    const later = MusicTrack(videoId: 'laterproof3', title: 'Later song');
    usePlayableMusicFixtures(db,
        verify: (video) => video.videoId == later.videoId
            ? laterProof.future
            : Future.value(true));
    await openPreview(tester);
    final seed = catalog.previews.single;
    const related = MusicTrack(
        videoId: 'secondsong2', title: 'Related song', artists: ['Artist']);
    catalog.related.complete(const [
      MusicTrack(videoId: 'firstsong01', title: 'Duplicate seed'),
      MusicTrack(videoId: 'not-online', title: 'Ineligible'),
      later,
      related,
      related,
    ]);
    await tester.pump();

    final previous = find.byWidgetPredicate((widget) =>
        widget is IconButton && widget.tooltip == 'Previous preview');
    final next = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Next preview');
    expect(tester.widget<IconButton>(previous).onPressed, isNull);
    await tester.drag(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.text('First song')),
        const Offset(-160, 0));
    await tester.pump();
    expect(find.text('Related song'), findsOneWidget);
    expect(tester.widget<IconButton>(next).onPressed, isNull);
    laterProof.complete(true);
    await tester.pump();
    expect(tester.widget<IconButton>(next).onPressed, isNotNull);
    expect(find.text('Related song'), findsOneWidget);
    final abandoned = catalog.previews.last;
    expect(abandoned.id, related.videoId);
    expect(seed.observer.isCurrent(), isFalse);
    expect(abandoned.observer.isCurrent(), isTrue);

    // A late failure from the first selection must leave the new one loading.
    seed.result.completeError(StateError('Obsolete request'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(previous);
    await tester.pump();
    expect(abandoned.observer.isCurrent(), isFalse);
    expect(catalog.previews.last.id, first.videoId);
    await tester.tap(next);
    await tester.pump();
    expect(catalog.previews.map((request) => request.id),
        [first.videoId, related.videoId, first.videoId, related.videoId]);

    final selected = catalog.previews.last;
    expect(selected.observer.isCurrent(), isTrue);
    selected.result.completeError(StateError('Current request failed'));
    await tester.pumpAndSettle();
    expect(find.text('This song couldn’t be previewed.'), findsOneWidget);
    expect(tester.widget<IconButton>(previous).onPressed, isNotNull);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(current.calls, isEmpty);
    expect(current.state.currentlyPlaying, first);
  });

  testWidgets('an external pause supersedes the preview operation',
      (tester) async {
    final catalog = useSongOperationCatalog();
    final current = await showSongActions(tester, initial: playingPlaylist());
    await openPreview(tester);

    current.pause();
    await tester.pumpAndSettle();
    expect(catalog.previews.single.observer.isCurrent(), isFalse);
    expect(catalog.radioIsCurrent!(), isFalse);
    expect(find.byType(AlertDialog), findsNothing);
    expect(current.requestedPlaying, isFalse);
    expect(current.state.playQueue.toList(), [second.videoId]);
  });

  testWidgets(
      'Back while a different radio seed occurrence loads preserves playback',
      (tester) async {
    final catalog = useSongOperationCatalog();
    final seedService = _RadioSeedService();
    service = seedService;
    app_globals.darkColorScheme = ColorScheme.fromSeed(
        seedColor: Colors.blue, brightness: Brightness.dark);
    await tester.runAsync(
        () => db.useServer(const Server(url: 'https://music.example')));
    final initial = mountedRadioPlaylist().copyWith(isMini: true, top: 500);
    final current = await showSongActions(tester,
        initial: initial,
        body: (_) => Stack(fit: StackFit.expand, children: [
              Align(alignment: Alignment.topCenter, child: songRow(first)),
              const Player(600),
            ]));
    await openRadio(tester);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    final opening = find.byType(MusicPlayerOpening);
    expect(tester.widget<MusicPlayerOpening>(opening).entry?.videoId,
        first.videoId);
    expect(seedService.requested, [first.videoId]);
    expect(catalog.seeds, isNull);
    await tester
        .tap(find.descendant(of: opening, matching: find.byTooltip('Back')));
    await tester.pump();
    seedService.source.complete(first);
    await tester.pumpAndSettle();
    expect(opening, findsNothing);
    expect(current.state.currentlyPlaying, same(initial.currentlyPlaying));
    expect(current.state.position, initial.position);
    expect(current.state.playQueue, initial.playQueue);
    expect(catalog.seeds, isNull);
  });

  testWidgets(
      'radio from a nested music page expands its mounted seed before related tracks arrive',
      (tester) async {
    final catalog = useSongOperationCatalog();
    final initial = mountedRadioPlaylist(playing: false).copyWith(isMini: true);
    final nested = GlobalKey<NavigatorState>();
    final current = await showSongActions(tester,
        initial: initial,
        body: (_) => Navigator(
            key: nested,
            onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) =>
                    Scaffold(body: songRow(initial.currentlyPlaying!)))));
    final row = find.byKey(const ValueKey('song-long-press-row'));
    final source = ModalRoute.of(tester.element(row));
    await openRadio(tester);
    expect(find.byType(MusicPlayerOpening), findsNothing);
    expect(ModalRoute.of(tester.element(row)), same(source));
    expect(source!.isCurrent, isTrue);
    expect(nested.currentState!.canPop(), isFalse);
    expect(Navigator.of(tester.element(row), rootNavigator: true).canPop(),
        isFalse);
    expect(current.state.isMini, isFalse);
    expect(current.state.currentlyPlaying, same(initial.currentlyPlaying));
    expect(current.state.videos, [initial.currentlyPlaying]);
    expect(current.isPlaylistLoading, isTrue);

    catalog.related
        .complete(const [MusicTrack(videoId: 'related0001', title: 'Related')]);
    await tester.pumpAndSettle();
    expect(find.byType(MusicPlayerOpening), findsNothing);
    expect(current.state.isMini, isFalse);
    expect(current.state.currentlyPlaying, same(initial.currentlyPlaying));
    expect(current.state.isPlaying, isFalse);
    expect(current.state.position, initial.position);
    expect(current.state.playQueue, ['related0001']);
  });

  testWidgets('TV can start radio from a browser without a mounted player',
      (tester) async {
    app_globals.isTv = true;
    app_globals.darkColorScheme = ColorScheme.fromSeed(
        seedColor: Colors.blue, brightness: Brightness.dark);
    settings = TestSettingsCubit(SettingsState.init(), app);
    const channel = MethodChannel('com.ryanheise.audio_session');
    final configuration = Completer<void>();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) => configuration.future);
    addTearDown(() {
      configuration.complete();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await show(tester, body: songRow(first));
    await openSongMenu(tester);
    final radio = find.text('Start related radio');
    expect(radio, findsOneWidget);
    await tester.tap(radio);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final opening = find.byType(MusicPlayerOpening);
    expect(tester.widget<MusicPlayerOpening>(opening).entry?.videoId,
        first.videoId);
    expect(
        find.descendant(
            of: opening,
            matching: find.byKey(const ValueKey('music-player-loading-ring'))),
        findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('song-long-press-row')), findsOneWidget);
  });

  testWidgets('Now Playing song menu shares the current playback timestamp',
      (tester) async {
    const server = Server(url: 'https://selected.example');
    await tester.runAsync(() => db.useServer(server));
    const channel = MethodChannel('dev.fluttercommunity.plus/share');
    final messenger = tester.binding.defaultBinaryMessenger;
    final shared = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      shared.add(call);
      return 'dev.fluttercommunity.plus/share/unavailable';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final initial = mountedRadioPlaylist();
    final song = initial.currentlyPlaying!;
    await showSongActions(tester,
        initial: initial,
        body: (_) => Builder(
            builder: (context) => TextButton(
                onPressed: () => MusicLibraryActions.showPlayingSongMenu(
                    context, song,
                    television: false),
                child: const Text('Now Playing actions'))));
    await tester.tap(find.text('Now Playing actions'));
    await tester.pumpAndSettle();
    final shareLink = find.text('Share song link');
    await tester.ensureVisible(shareLink);
    await tester.tap(shareLink);
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsOneWidget);
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    await tester.tap(find.text('Share YouTube link'));
    await tester.pumpAndSettle();
    expect(shared.single.arguments, {
      'text': 'https://www.youtube.com/watch?v=${song.videoId}&t=37',
    });
  });

  testWidgets('Now Playing switches the active occurrence', (tester) async {
    const alternate = Server(url: 'https://music-alternate.example');
    final initial = mountedRadioPlaylist();
    final song = initial.currentlyPlaying!.copyWith(isListed: true);
    final current = await showSongActions(tester,
        initial: initial.copyWith(currentlyPlaying: song),
        body: (_) => Builder(
            builder: (context) => TextButton(
                onPressed: () => MusicLibraryActions.showPlayingSongMenu(
                    context, song,
                    television: false),
                child: const Text('Now Playing actions'))));
    current.instanceChoices = [alternate];
    await tester.tap(find.text('Now Playing actions'));
    await tester.pumpAndSettle();
    expect(find.text('Play on another instance…'), findsNothing);
    await tester.tap(find.text('Switch instance'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(alternate.url));
    await tester.pumpAndSettle();
    expect(current.activeInstances, [(alternate, playbackQueueId(song))]);
    expect(current.browsedInstances, isEmpty);

    current.instanceSelectionFailure = StateError('fixture failure');
    await tester.tap(find.text('Now Playing actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Switch instance'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(alternate.url));
    await tester.pumpAndSettle();
    expect(
        find.text(
            'Could not use this instance. Reopen the picker and try again.'),
        findsOneWidget);
  });

  for (final television in [false, true]) {
    testWidgets(
        'Now Playing starts a mix from the mounted song on TV=$television',
        (tester) async {
      app_globals.isTv = television;
      app.useServer(const Server(url: 'https://music.example'));
      final catalog = useSongOperationCatalog();
      final initial = mountedRadioPlaylist(playing: !television);
      final mounted = initial.currentlyPlaying!;
      final current = await showSongActions(tester,
          initial: initial,
          body: (_) => Builder(
              builder: (context) => TextButton(
                  onPressed: () => MusicLibraryActions.showPlayingSongMenu(
                      context, mounted,
                      television: television),
                  child: const Text('Now Playing actions'))));
      final occurrence = current.playbackOccurrenceRevision;

      await tester.tap(find.text('Now Playing actions'));
      await tester.pumpAndSettle();
      final mix = find.text('Start a mix');
      await tester.ensureVisible(mix);
      await tester.tap(mix);
      await tester.pumpAndSettle();
      expect(catalog.seeds, [mounted.videoId]);
      expect(current.hasActiveMusicMix, isTrue);
      expect(current.musicQueueTitle, 'Mix from First song');
      expect(current.isPlaylistLoading, isTrue);
      expect(current.state.videos.map(playbackQueueId),
          [playbackQueueId(mounted)]);

      const related = MusicTrack(videoId: 'related0001', title: 'Related');
      catalog.related.complete(const [related]);
      await tester.pumpAndSettle();
      expect(current.state.playQueue, [related.videoId]);
      expect(current.isPlaylistLoading, isFalse);
      expect(current.state.currentlyPlaying, same(mounted));
      expect(current.state.currentQueueId, playbackQueueId(mounted));
      expect(current.playbackOccurrenceRevision, occurrence);
      expect(current.state.position, initial.position);
      expect(current.requestedPlaying, initial.isPlaying);
      expect(current.state.mediaCommand, same(initial.mediaCommand));
    });
  }

  for (final playing in [true, false]) {
    testWidgets('Now Playing starts radio with playing=$playing at 37 seconds',
        (tester) async {
      final catalog = useSongOperationCatalog();
      final initial = mountedRadioPlaylist(playing: playing);
      final mounted = initial.currentlyPlaying!;
      final current = await showSongActions(tester,
          initial: initial,
          body: (_) => Builder(
              builder: (context) => TextButton(
                  onPressed: () => MusicLibraryActions.showPlayingSongMenu(
                      context, mounted,
                      television: false),
                  child: const Text('Now Playing actions'))));
      final occurrence = current.playbackOccurrenceRevision;
      final positionGeneration = current.playbackPositionGeneration;
      void expectMountedSeed() {
        expect(current.calls, isEmpty);
        expect(current.state.currentlyPlaying, same(mounted));
        expect(current.state.currentQueueId, playbackQueueId(mounted));
        expect(current.playbackOccurrenceRevision, occurrence);
        expect(current.playbackPositionGeneration, positionGeneration);
        expect(current.state.position, initial.position);
        expect(current.state.isPlaying, playing);
        expect(current.requestedPlaying, playing);
        expect(current.state.mediaCommand, same(initial.mediaCommand));
      }

      await tester.tap(find.text('Now Playing actions'));
      await tester.pumpAndSettle();
      await openRadio(tester, menuOpen: true);
      expect(catalog.seeds, [mounted.videoId]);
      expectMountedSeed();
      expect(current.musicQueueTitle, 'Radio · First song');
      expect(current.state.videos.map(playbackQueueId),
          [playbackQueueId(mounted)]);
      expect(current.state.playedVideos, isEmpty);
      expect(current.state.playQueue, isEmpty);
      expect(current.isPlaylistLoading, isTrue);
      expect(find.byType(MusicPlayerOpening), findsNothing);

      const related = MusicTrack(videoId: 'related0001', title: 'Related');
      catalog.related.complete(const [related]);
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expectMountedSeed();
      expect(current.state.videos.map(playbackQueueId),
          [playbackQueueId(mounted), related.videoId]);
      expect(current.state.playedVideos, isEmpty);
      expect(current.state.playQueue, [related.videoId]);
      expect(current.musicQueueTitle, 'Radio · First song');
    });
  }

  testWidgets(
      'leaving the radio source page does not cancel the mounted station',
      (tester) async {
    final catalog = useSongOperationCatalog();
    final initial = mountedRadioPlaylist();
    final current = await showSongActions(tester,
        initial: initial, body: (_) => const Text('Music library'));
    final navigator = Navigator.of(tester.element(find.text('Music library')));
    unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) => BlocProvider<PlayerCubit>.value(
            value: current,
            child: Scaffold(body: songRow(initial.currentlyPlaying!))))));
    await tester.pumpAndSettle();
    await openRadio(tester);
    expect(catalog.seeds, [first.videoId]);
    expect(find.byType(MusicPlayerOpening), findsNothing);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.text('Music library'), findsOneWidget);
    expect(catalog.radioIsCurrent!(), isTrue);
    final matches = List.generate(
        9,
        (index) =>
            MusicTrack(videoId: 'related000$index', title: 'Related $index'));
    catalog.related.complete([
      const MusicTrack(videoId: 'firstsong01', title: 'Seed'),
      matches.first,
      ...matches,
    ]);
    await tester.pumpAndSettle();
    // The fixture repeats the same nine songs for every anchor. Let the
    // station finish checking those anchors after the source page is gone.
    for (var i = 0; i < matches.length && !current.playlistComplete; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(current.playlistComplete, isTrue);
    expect(current.calls, isEmpty);
    expect(current.state.currentlyPlaying, same(initial.currentlyPlaying));
    expect(find.text('Music library'), findsOneWidget);
    expect(current.state.playQueue, matches.map((track) => track.videoId));
  });

  testWidgets('radio keeps manual Play Next entries and skips duplicates',
      (tester) async {
    final catalog = useSongOperationCatalog();
    final initial = mountedRadioPlaylist();
    final current = await showSongActions(tester,
        initial: initial, body: (_) => songRow(initial.currentlyPlaying!));
    await openRadio(tester);
    expect(catalog.radioIsCurrent!(), isTrue);
    expect(current.state.currentlyPlaying, same(initial.currentlyPlaying));
    expect(current.state.playQueue, isEmpty);
    final playlistGeneration = current.playlistGeneration;
    current.playVideoNext(second);
    final edited = current.state;
    expect(edited.playQueue, [second.videoId]);
    expect(current.playlistGeneration, playlistGeneration);
    expect(catalog.radioIsCurrent!(), isTrue);

    catalog.related.complete(const [
      MusicTrack(videoId: 'secondsong2', title: 'Already queued'),
      MusicTrack(videoId: 'related0001', title: 'Related'),
    ]);
    await tester.pumpAndSettle();
    expect(current.calls, isEmpty);
    expect(current.state.currentlyPlaying, same(initial.currentlyPlaying));
    expect(current.state.playQueue, [second.videoId, 'related0001']);
    expect(current.state.videos.map((video) => video.videoId),
        [first.videoId, second.videoId, 'related0001']);
  });

  testWidgets(
      'a profile switch prevents the current radio lookup from applying',
      (tester) async {
    final catalog = useSongOperationCatalog();
    final next =
        (await tester.runAsync(() => db.createProfile('Another person')))!;
    final initial = mountedRadioPlaylist();
    final current = await showSongActions(tester,
        initial: initial, body: (_) => songRow(initial.currentlyPlaying!));
    await openRadio(tester);
    expect(catalog.radioIsCurrent!(), isTrue);
    expect(current.state.currentlyPlaying, same(initial.currentlyPlaying));
    expect(current.state.playQueue, isEmpty);

    await tester.runAsync(() async {
      await db.useProfile(next.id);
      app.profileChanged(next.id);
    });
    await tester.pump();
    final switched = current.state;
    expect(catalog.radioIsCurrent!(), isFalse);
    catalog.related
        .complete(const [MusicTrack(videoId: 'related0001', title: 'Related')]);
    await tester.pumpAndSettle();
    expect(catalog.radioIsCurrent!(), isFalse);
    expect(find.byType(AlertDialog), findsNothing);
    expect(current.calls, isEmpty);
    expect(current.state, same(switched));
  });

  for (final failed in [false, true]) {
    testWidgets(
        failed
            ? 'the radio queue retries a failed lookup while its seed keeps playing'
            : 'the radio queue completes an empty lookup while its seed keeps playing',
        (tester) async {
      final catalog = useSongOperationCatalog();
      final initial = mountedRadioPlaylist();
      final current = await showSongActions(tester,
          initial: initial,
          body: (_) => Column(children: [
                songRow(initial.currentlyPlaying!),
                const Expanded(child: MusicQueue()),
              ]));
      Finder queueText(String label) => find.descendant(
          of: find.byType(MusicQueue), matching: find.text(label));
      final loading = queueText('Loading more playlist videos…');
      final error = queueText('Could not load the rest of this playlist.');
      final retry = queueText('Retry');
      void expectSeedPlaying() {
        expect(current.calls, isEmpty);
        expect(current.state.currentlyPlaying, same(initial.currentlyPlaying));
        expect(current.state.isPlaying, isTrue);
        expect(current.state.position, initial.position);
        expect(find.byType(MusicPlayerOpening), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
      }

      await openRadio(tester);
      expectSeedPlaying();
      expect(current.isPlaylistLoading, isTrue);
      expect(current.playlistComplete, isFalse);
      expect(loading, findsOneWidget);
      expect(retry, findsNothing);

      if (failed) {
        catalog.related.completeError(StateError('Lookup unavailable'));
      } else {
        catalog.related.complete(const []);
      }
      await tester.pumpAndSettle();
      expectSeedPlaying();
      expect(current.state.videos, [same(initial.currentlyPlaying)]);
      expect(current.state.playQueue, isEmpty);
      expect(current.isPlaylistLoading, isFalse);
      expect(loading, findsNothing);
      expect(catalog.seeds, [first.videoId]);

      if (failed) {
        expect(current.playlistLoadingError, isNotNull);
        expect(current.playlistComplete, isFalse);
        expect(error, findsOneWidget);
        expect(retry, findsOneWidget);
        catalog.related = Completer<List<MusicTrack>>();
        catalog.seeds = null;
        await tester.tap(retry);
        await tester.pump();
        expectSeedPlaying();
        expect(current.isPlaylistLoading, isTrue);
        expect(loading, findsOneWidget);
        expect(retry, findsNothing);
        expect(catalog.seeds, [first.videoId]);
        const related = MusicTrack(videoId: 'related0001', title: 'Related');
        catalog.related.complete(const [related]);
        await tester.pumpAndSettle();
        expectSeedPlaying();
        expect(current.state.playQueue, [related.videoId]);
        expect(queueText(related.title), findsOneWidget);
        expect(loading, findsNothing);
      } else {
        expect(current.playlistComplete, isTrue);
      }
      expect(current.playlistLoadingError, isNull);
      expect(error, findsNothing);
      expect(retry, findsNothing);
    });
  }

  testWidgets('Play full song cancels preview loading and starts Music at zero',
      (tester) async {
    final catalog = useSongOperationCatalog();
    final current = await showSongActions(tester, initial: playingPlaylist());
    await openPreview(tester);

    await tester.tap(find.text('Play full song'));
    await tester.pumpAndSettle();
    final preview = catalog.previews.single;
    expect(preview.observer.isCurrent(), isFalse);
    expect(current.calls.single.videos, [first]);
    expect(current.calls.single.fromMusic, isTrue);
    expect(current.calls.single.audio, isTrue);
    expect(current.calls.single.startAt, Duration.zero);

    preview.result.complete(MusicTrack(
        videoId: first.videoId,
        title: first.musicMetadata!.title,
        playbackVideo: first));
    await tester.pumpAndSettle();
    expect(current.calls, hasLength(1));
  });

  Future<void> verifyPreviewHandoff(
      WidgetTester tester, _HandoffOutcome outcome) async {
    const server = Server(url: 'https://preview.example');
    await tester.runAsync(() async {
      await db.upsertServer(server);
      await db.useServer(server);
    });
    final originalPlatform = JustAudioPlatform.instance;
    final platform = JustAudioPlatform.instance = _PreviewPlatform();
    addTearDown(() {
      if (!platform.release.isCompleted) platform.release.complete();
      JustAudioPlatform.instance = originalPlatform;
    });
    final catalog = useSongOperationCatalog();
    final finished = Completer<void>();
    final secondFinished = Completer<void>();
    final showRow = ValueNotifier<Video?>(first);
    addTearDown(showRow.dispose);
    final current = await showSongActions(tester,
        initial: playingPlaylist(),
        body: (_) => ValueListenableBuilder(
              valueListenable: showRow,
              builder: (_, visible, __) => visible == null
                  ? const SizedBox.shrink()
                  : songRow(visible,
                      onMenuDone: (visible == first ? finished : secondFinished)
                          .complete),
            ));
    current.acknowledgePause = true;
    final originalTransport = current.transportIntentRevision;
    await openPreview(tester);
    catalog.previews.single.result.complete(MusicTrack(
      videoId: first.videoId,
      title: first.musicMetadata!.title,
      playbackVideo: first.copyWith(
        lengthSeconds: 60,
        adaptiveFormats: [
          AdaptiveFormat.fromJson({
            'url': '${server.url}/videoplayback',
            'itag': '140',
            'type': 'audio/mp4',
            'clen': '300000',
            'lmt': '1',
            'projectionType': 'RECTANGULAR',
          }),
        ],
      ),
    ));
    Future<void> pumpUntil(bool Function() condition) async {
      const interval = Duration(milliseconds: 20);
      for (var attempt = 0; attempt < 25 && !condition(); attempt++) {
        await tester.runAsync(() => Future<void>.delayed(interval));
        await tester.pump(interval);
      }
    }

    final playing = find.textContaining('Playing up to 15 seconds');
    await pumpUntil(() => playing.evaluate().isNotEmpty);
    expect(playing, findsOneWidget);
    expect(current.state.isPlaying, isFalse);
    expect(current.transportIntentRevision, originalTransport + 1);

    await tester.tap(find.text('Play full song'));
    await pumpUntil(() => platform.disposing.isCompleted);
    expect(platform.disposing.isCompleted, isTrue);
    expect(current.calls, isEmpty);
    final dialog = find.byType(AlertDialog);
    if (outcome != _HandoffOutcome.play) {
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(dialog, findsNothing);
      expect(current.calls, isEmpty);
      showRow.value = null;
      await tester.pump();
      expect(find.byKey(const ValueKey('song-long-press-row')), findsNothing);
    }
    switch (outcome) {
      case _HandoffOutcome.play || _HandoffOutcome.back:
        break;
      case _HandoffOutcome.profileChanged:
        app.profileChanged('other-profile');
      case _HandoffOutcome.proxyChanged:
        await NetworkProxy.instance
            .initialize(saved: '{}', configureNative: false);
      case _HandoffOutcome.newerTap:
        await current.selectMusicOccurrence(
            const MusicSelectionOccurrence(
                source: 'other row',
                id: 'secondsong2',
                title: 'Second song',
                entry: second),
            (_) => current.playVideo([second], audio: true, fromMusic: true));
      case _HandoffOutcome.newerPreview:
        showRow.value = second;
        await tester.pump();
        await openPreview(tester);
        await tester.tap(find.text('Play full song'));
        await tester.pump();
        expect(current.calls, isEmpty);
    }
    await tester.pump();
    platform.release.complete();
    await pumpUntil(() =>
        finished.isCompleted &&
        (outcome != _HandoffOutcome.newerPreview ||
            secondFinished.isCompleted) &&
        dialog.evaluate().isEmpty);
    expect(finished.isCompleted, isTrue);
    expect(dialog, findsNothing);
    await tester.pumpAndSettle();
    if (outcome == _HandoffOutcome.play || outcome == _HandoffOutcome.back) {
      expect(current.calls.single.videos, [first]);
      expect(current.calls.single.startAt, Duration.zero);
      if (outcome == _HandoffOutcome.back) expect(current.state.isMini, isTrue);
    } else if (outcome == _HandoffOutcome.newerTap ||
        outcome == _HandoffOutcome.newerPreview) {
      expect(current.calls.single.videos, [second]);
    } else {
      expect(current.calls, isEmpty);
      expect(current.state.playQueue.toList(), [second.videoId]);
    }
    expect(current.transportIntentRevision, originalTransport + 1);
    expect(current.requestedPlaying, isFalse);
  }

  testWidgets('Play full song waits for the preview decoder to shut down',
      (tester) => verifyPreviewHandoff(tester, _HandoffOutcome.play));

  for (final failure in [
    'renditionUnplayable',
    'hasInstanceCooldown',
    'playRendition',
    'nativeRendition',
    'nativeCooldown',
    'cancelled'
  ]) {
    testWidgets('preview handles $failure within the chosen recording',
        (tester) async {
      const server = Server(url: 'https://preview.example');
      await tester.runAsync(() async {
        await db.upsertServer(server);
        await db.useServer(server);
      });
      final loads = <String>[];
      final firstLoad = Completer<void>();
      final firstPlay = Completer<void>();
      final positions = <Duration>[];
      final postOpen =
          failure.startsWith('native') || failure == 'playRendition';
      final platform = _PreviewPlatform()..release.complete();
      platform.beforePlay = (decoder) async {
        if (loads.length != 1 || !postOpen) return;
        firstPlay.complete();
        await firstLoad.future;
        final error =
            PlatformException(code: '0', message: 'Preview error', details: {
          'index': 0,
          'renditionUnplayable': true,
          if (failure == 'nativeCooldown') 'hasInstanceCooldown': true,
        });
        if (failure == 'playRendition') throw error;
        // Android sends typed transport details followed by the final native
        // playhead, regardless of whether the play method has returned.
        decoder.events.addError(error);
        decoder.events.add(PlaybackEventMessage(
          processingState: ProcessingStateMessage.idle,
          errorCode: 0,
          errorMessage: error.message,
          updateTime: DateTime.now(),
          updatePosition: const Duration(seconds: 2),
          bufferedPosition: const Duration(seconds: 5),
          duration: const Duration(seconds: 15),
          icyMetadata: null,
          currentIndex: 0,
          androidAudioSessionId: null,
        ));
      };
      platform.beforeLoad = (request) async {
        AudioSourceMessage source = request.audioSourceMessage;
        if (source is ConcatenatingAudioSourceMessage) {
          source = source.children.single;
        }
        final clipped = source as ClippingAudioSourceMessage;
        loads.add(clipped.child.uri);
        positions.add(request.initialPosition ?? Duration.zero);
        expect(clipped.end, const Duration(seconds: 15));
        if (loads.length == 1 && !postOpen) {
          await firstLoad.future;
          throw PlatformException(code: '0', details: {
            'index': 0,
            failure == 'cancelled' ? 'renditionUnplayable' : failure: true,
          });
        }
      };
      final original = JustAudioPlatform.instance;
      JustAudioPlatform.instance = platform;
      addTearDown(() => JustAudioPlatform.instance = original);
      final catalog = useSongOperationCatalog();
      final current = await showSongActions(tester, initial: playingPlaylist());
      current.acknowledgePause = true;
      final before = current.transportIntentRevision;
      await openPreview(tester);
      const signed = '&sig=a%2fb%2Bc&part=1&part=2';
      catalog.previews.single.result.complete(MusicTrack(
          videoId: first.videoId,
          title: first.musicMetadata!.title,
          playbackVideo: first.copyWith(lengthSeconds: 180, adaptiveFormats: [
            for (final itag in [251, 140])
              AdaptiveFormat.fromJson({
                'url': '/videoplayback?itag=$itag$signed',
                'type': itag == 251 ? 'audio/webm' : 'audio/mp4',
                'itag': itag,
                'bitrate': itag * 1000,
              }),
          ])));
      Future<void> waitFor(bool Function() condition) async {
        for (var i = 0; i < 30 && !condition(); i++) {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(condition(), isTrue);
      }

      await waitFor(() => postOpen ? firstPlay.isCompleted : loads.isNotEmpty);
      expect(current.state.isPlaying, !postOpen);
      expect(current.transportIntentRevision, before + (postOpen ? 1 : 0));
      if (failure == 'cancelled') {
        await tester.binding.handlePopRoute();
        await tester.pump();
      }
      firstLoad.complete();
      final recovered = {
        'renditionUnplayable',
        'nativeRendition',
        'playRendition'
      }.contains(failure);
      final status = recovered
          ? find.textContaining('Playing up to 15 seconds')
          : find.text('This song couldn’t be previewed.');
      await waitFor(() => failure == 'cancelled'
          ? find.byType(AlertDialog).evaluate().isEmpty
          : status.evaluate().isNotEmpty && (!recovered || loads.length == 2));
      expect(loads, [
        '${server.url}/videoplayback?itag=251$signed',
        if (recovered) '${server.url}/videoplayback?itag=140$signed',
      ]);
      expect(catalog.previews.map((row) => row.id), [first.videoId]);
      expect(current.calls, isEmpty);
      expect(current.state.playQueue.toList(), [second.videoId]);
      expect(positions, [
        Duration.zero,
        if (recovered)
          failure == 'nativeRendition'
              ? const Duration(seconds: 2)
              : Duration.zero,
      ]);
      if (failure == 'nativeCooldown') {
        await waitFor(() => current.transportIntentRevision == before + 2);
        expect(current.requestedPlaying, isTrue);
      } else {
        expect(current.transportIntentRevision, before + (recovered ? 1 : 0));
      }
      expect(
          MusicListeningHistory.forProfile(db, db.profileId).events(), isEmpty);
      expect(db.getPlaybackHistory(PlaybackHistoryOrigin.music), isEmpty);
      if (failure != 'cancelled') await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    });
  }

  testWidgets('Play full song cancels the handoff when the profile changes',
      (tester) => verifyPreviewHandoff(tester, _HandoffOutcome.profileChanged));

  testWidgets('Back dismisses the preview while Play full song keeps loading',
      (tester) => verifyPreviewHandoff(tester, _HandoffOutcome.back));

  testWidgets('a newer tap supersedes Play full song after Back',
      (tester) => verifyPreviewHandoff(tester, _HandoffOutcome.newerTap));

  testWidgets(
      'two Play full song handoffs waiting on a decoder keep the newest song',
      (tester) => verifyPreviewHandoff(tester, _HandoffOutcome.newerPreview));

  testWidgets('a proxy change after Back invalidates Play full song',
      (tester) => verifyPreviewHandoff(tester, _HandoffOutcome.proxyChanged));

  testWidgets('Play full song preserves the original row playback queue',
      (tester) async {
    useSongOperationCatalog();
    final current = await showSongActions(tester,
        body: (player) => songRow(second,
            onPlay: () => player.playVideo([first, second],
                startIndex: 1, audio: true, fromMusic: true)));
    await openPreview(tester);

    await tester.tap(find.text('Play full song'));
    await tester.pumpAndSettle();
    expect(current.calls.single.videos, [first, second]);
    expect(current.calls.single.startIndex, 1);
  });

  testWidgets('Play full song opens the selected preview recording',
      (tester) async {
    final catalog = useSongOperationCatalog();
    final current = await showSongActions(tester,
        body: (player) => songRow(first,
            onPlay: () => player.playVideo([first], fromMusic: true)));
    await openPreview(tester);

    catalog.related.complete([
      MusicTrack(
        videoId: second.videoId,
        title: first.musicMetadata!.title,
        artists: const ['Alternate recording'],
      )
    ]);
    await tester.pump();
    await tester.tap(find.byTooltip('Next preview'));
    await tester.pump();
    expect(find.text('Alternate recording'), findsOneWidget);

    await tester.tap(find.text('Play full song'));
    await tester.pumpAndSettle();
    final selected = current.calls.single.videos.single;
    expect(selected.videoId, second.videoId);
    expect(selected.musicMetadata!.artist, 'Alternate recording');
    expect(current.calls.single.startAt, Duration.zero);
  });

  testWidgets('Play full song from a song menu keeps the matching active queue',
      (tester) async {
    useSongOperationCatalog();
    final current = await showSongActions(tester,
        initial: playingPlaylist().copyWith(isMini: false),
        body: (_) => Builder(
            builder: (context) => TextButton(
                onPressed: () => MusicLibraryActions.showSongMenu(
                    context, first,
                    inPlayer: true),
                child: const Text('Song row actions'))));
    await tester.tap(find.text('Song row actions'));
    await tester.pumpAndSettle();
    await openPreview(tester, menuOpen: true);

    await tester.tap(find.text('Play full song'));
    await tester.pumpAndSettle();
    expect(current.calls, isEmpty);
    expect(current.state.position, Duration.zero);
    expect(current.state.currentlyPlaying, first);
    expect(current.state.playQueue.toList(), [second.videoId]);
  });

  testWidgets('playlist selection Play next inserts every occurrence in order',
      (tester) async {
    var completed = 0;
    final source = PlaylistReference(
        kind: PlaylistSourceKind.local,
        playlistId: 'local:selected',
        profileId: db.profileId);
    final current = await showSongActions(tester,
        initial: playingPlaylist(),
        body: (_) => MusicPlaylistSelectionActions(
            videos: const [second, first, second],
            recommendationSource: source,
            onPlay: (_) async => fail('Play next must retain the decoder'),
            onCompleted: () => completed++,
            isCurrent: () => true));
    // Let the real queue checkpoint finish on the database's clock.
    current.enqueueZone = await tester.runAsync(() async => Zone.current);
    await tester.tap(find.byTooltip('Actions for selected songs'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Play next'));
    await tester.pumpAndSettle();
    // The enqueue result also returns from that zone to the popup callback.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();

    final state = current.state;
    expect(completed, 1);
    expect(current.enqueuedRecommendationSource, source);
    expect(state.currentlyPlaying, same(first));
    expect(state.position, const Duration(seconds: 37));
    expect(state.isPlaying, isTrue);
    expect(current.calls, isEmpty);
    expect(state.videos.map((song) => song.videoId), [
      first.videoId,
      second.videoId,
      first.videoId,
      second.videoId,
      second.videoId,
    ]);
    expect(state.videos.map(playbackQueueId).toSet(), hasLength(5));
    expect(state.playQueue.toList(), [
      ...state.videos.skip(1).take(3).map(playbackQueueId),
      second.videoId,
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final change in [
    'source selection',
    'queue generation',
    'player owner'
  ]) {
    testWidgets('open playlist Play next rejects a changed $change',
        (tester) async {
      var valid = true;
      var completed = 0;
      final replaced = ValueNotifier(false);
      addTearDown(replaced.dispose);
      late _PlaybackPlayer replacement;
      final current = await showSongActions(tester, initial: playingPlaylist(),
          body: (original) {
        replacement = _PlaybackPlayer(playingPlaylist(), settings!);
        addTearDown(replacement.close);
        return ValueListenableBuilder<bool>(
            valueListenable: replaced,
            builder: (_, switched, child) => BlocProvider<PlayerCubit>.value(
                value: switched ? replacement : original, child: child!),
            child: MusicPlaylistSelectionActions(
                videos: const [second],
                onPlay: (_) async => fail('A stale menu cannot start playback'),
                onCompleted: () => completed++,
                isCurrent: () => valid));
      });
      await tester.tap(find.byTooltip('Actions for selected songs'));
      await tester.pumpAndSettle();
      switch (change) {
        case 'source selection':
          valid = false;
        case 'queue generation':
          // A new queue may contain exactly the same songs and position.
          current.queueReplacements++;
        case 'player owner':
          replaced.value = true;
      }
      await tester.pump();
      await tester.tap(find.text('Play next'));
      await tester.pumpAndSettle();
      expect(completed, 0);
      for (final destination in [current, replacement]) {
        expect(destination.state.videos, [first, second]);
        expect(destination.state.playQueue.toList(), [second.videoId]);
        expect(destination.state.currentlyPlaying, same(first));
        expect(destination.state.position, const Duration(seconds: 37));
        expect(destination.calls, isEmpty);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  Future<_PlaybackPlayer> showDownloadedSong(
      WidgetTester tester, DownloadedVideo video,
      {bool saveSongCover = false}) async {
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    final documents = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('videre-download-song-menu-')))!;
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => documents.path);
    final thumbnailPath = (await tester.runAsync(() => video.thumbnailPath))!;
    final thumbnailImage = FileImage(File(thumbnailPath));
    FileImage? songCoverImage;

    // File and codec work runs on the real clock. Their UI callbacks still
    // need test frames to show the decoded image or finish a file lookup.
    Future<void> waitForFixture(bool Function() ready, String reason) async {
      await tester.runAsync(() async {
        final elapsed = Stopwatch()..start();
        while (!ready() && elapsed.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
          await tester.pump(const Duration(milliseconds: 16));
        }
      });
      expect(ready(), isTrue, reason: reason);
    }

    Future<void> waitForImage(FileImage image) {
      final decoded = find.descendant(
          of: find.image(image),
          matching: find.byWidgetPredicate(
              (widget) => widget is RawImage && widget.image != null));
      return waitForFixture(() => decoded.evaluate().isNotEmpty,
          'The download row must render ${image.file.path}.');
    }

    addTearDown(() async {
      // The visible thumbnail owns a separate file lookup from CompactVideo's
      // cubit. Finish that lookup before disposing the row and its image cache.
      final lookups = tester.widgetList<FutureBuilder<String?>>(
        find.descendant(
          of: find.byType(DownloadedVideoView),
          matching: find.byType(FutureBuilder<String?>),
        ),
      );
      var pending = 0;
      for (final lookup in lookups) {
        if (lookup.future == null) continue;
        pending++;
        unawaited(lookup.future!.then<void>((_) {
          pending--;
        }));
      }
      if (pending != 0) {
        await waitForFixture(() => pending == 0, 'Poster lookups must finish.');
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await thumbnailImage.evict();
        await songCoverImage?.evict();
        await documents.delete(recursive: true);
      });
      messenger.setMockMethodCallHandler(pathProvider, null);
    });
    await tester.runAsync(() async {
      final image = File('assets/icon.png');
      await image.copy(thumbnailPath);
      if (saveSongCover) {
        final cover = (await video.songCoverFile)!;
        await cover.parent.create(recursive: true);
        await image.copy(cover.path);
        songCoverImage = FileImage(cover);
      }
    });
    final downloads = _Downloads(state: DownloadManagerState(videos: [video]));
    final current = await showSongActions(tester,
        body: (_) => BlocProvider<DownloadManagerCubit>.value(
              value: downloads,
              child: DownloadedVideoView(video: video),
            ));
    if (video.musicMetadata != null) {
      final artwork = find.byType(MusicPlaybackArtwork);
      expect(artwork, findsOneWidget);
      final lookup = tester.widget<FutureBuilder<File?>>(find.descendant(
          of: artwork, matching: find.byType(FutureBuilder<File?>)));
      var pending = true;
      unawaited(lookup.future!.then<void>((_) {
        pending = false;
      }));
      await waitForFixture(() => !pending, 'Song cover lookup must finish.');
      await tester.pumpAndSettle();
      expect(find.image(thumbnailImage), findsNothing);
      final cover = songCoverImage;
      if (cover == null) {
        expect(
            find.descendant(
                of: artwork, matching: find.byIcon(Icons.music_note)),
            findsOneWidget);
      } else {
        await waitForImage(cover);
      }
      return current;
    }
    await waitForImage(thumbnailImage);
    return current;
  }

  testWidgets('holding a song offers Play, Play next and Add to queue',
      (tester) async {
    final current = await showSongActions(tester);
    final before = current.state;
    await openSongMenu(tester);
    expect(current.calls, isEmpty,
        reason: 'Holding must open the menu without executing the tap action.');
    expect(current.state.currentQueueId, before.currentQueueId);
    expect(current.state.videos, before.videos);
    expect(current.state.playQueue.toList(), before.playQueue.toList());
    expect(current.state.position, before.position);
    for (final action in ['play', 'play-next', 'add-to-queue']) {
      expect(find.byKey(ValueKey('music-song-$action')), findsOneWidget);
    }
    expect(find.text('Play'), findsOneWidget);
    expect(find.text('Play next'), findsOneWidget);
    expect(find.text('Add to queue'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('music-song-play')));
    await tester.pumpAndSettle();
    expect(current.calls, hasLength(1));
    expect(current.calls.single.videos, [first]);
    expect(current.calls.single.audio, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('song menu Likes and Saves stay independent', (tester) async {
    final library = MusicLibraryService.forProfile(db, db.profileId);
    await tester.runAsync(() => library.save(MusicLibraryEntry.song(first)));
    await show(tester, body: const MusicLibraryActions(videos: [first]));
    final menus = find.byTooltip('Music actions');
    await tester.tap(menus);
    await tester.pumpAndSettle();
    final like = find.byKey(const ValueKey('music-song-like'));
    expect(find.text('Like song'), findsOneWidget);
    expect(find.text('Remove saved song'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(like);
      await tester.pumpAndSettle();
      await Future.doWhile(() async {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        return !library.isLiked(first.videoId);
      }).timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    await tester.tap(menus);
    await tester.pumpAndSettle();
    expect(find.text('Unlike song'), findsOneWidget);
    expect(find.text('Remove saved song'), findsOneWidget);
  });

  testWidgets('automatic collections use Likes and only Music history',
      (tester) async {
    final session = MusicLibrarySession(app);
    await tester.runAsync(() async {
      await session.setSongLiked(MusicLibraryEntry.song(first), liked: true);
      await session.library.save(MusicLibraryEntry.song(second));
      await db.recordPlaybackHistory(PlaybackHistoryOrigin.music,
          HistoryVideoCache(second.videoId, 'Recent song', 'Artist', ''));
      MusicListeningEvent listen(
              String id, String track, String title, int day) =>
          MusicListeningEvent(
            id: id,
            source: MusicListeningSource.catalog,
            entry: HistoryVideoCache(track, title, 'Artist', '')
              ..created = DateTime.utc(2026, 9, day),
          );
      await MusicListeningHistory.forProfile(db, db.profileId).merge([
        listen('older-play', first.videoId, 'First song', 1),
        listen('another-play', first.videoId, 'First song', 2),
        listen('newest-play', 'thirdsong03', 'Newest event', 3),
      ]);
      await db.recordPlaybackHistory(PlaybackHistoryOrigin.video,
          HistoryVideoCache('watchonly12', 'Video history', 'Artist', ''));
    });
    await show(tester, body: MusicAutomaticCollectionsPage(session: session));
    await tester.tap(find.text('Liked songs'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-automatic-track-firstsong01')),
        findsOneWidget);
    expect(find.text('Second song'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Recently played'));
    await tester.pumpAndSettle();
    expect(find.text('Recent song'), findsOneWidget);
    expect(find.text('Video history'), findsNothing);
    expect(find.text('First song'), findsOneWidget);
    expect(find.text('Newest event'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Most played'));
    await tester.pumpAndSettle();
    expect(find.text('Recent song'), findsNothing);
    expect(tester.getTopLeft(find.text('First song')).dy,
        lessThan(tester.getTopLeft(find.text('Newest event')).dy));
  });

  testWidgets('held Play retains the original collection playback callback',
      (tester) async {
    final replacement = ValueNotifier(false);
    addTearDown(replacement.dispose);
    final current = await showSongActions(tester,
        body: (playback) => ValueListenableBuilder<bool>(
              valueListenable: replacement,
              builder: (context, changed, _) => songRow(
                changed ? second : first,
                onPlay: () => playback.playVideo(
                  changed ? [second, first] : [first, second],
                  audio: true,
                  startIndex: 0,
                ),
              ),
            ));
    await openSongMenu(tester);
    replacement.value = true;
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-song-play')));
    await tester.pumpAndSettle();
    expect(current.calls, hasLength(1));
    expect(current.calls.single.videos, [first, second]);
    expect(current.calls.single.audio, isTrue);
    expect(current.calls.single.startIndex, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final audio in [true, false]) {
    for (final next in [true, false]) {
      testWidgets(
          'held ${next ? 'Play next' : 'Add to queue'} preserves current occurrence and duplicates in ${audio ? 'audio' : 'video'} mode',
          (tester) async {
        final entries = assignPlaybackQueueIds([first, second, first]);
        final originalIds = entries.map(playbackQueueId).toList();
        final upcoming = originalIds.skip(1).toList();
        const position = Duration(seconds: 37);
        final replacement = ValueNotifier(false);
        addTearDown(replacement.dispose);
        final current = await showSongActions(tester,
            initial: PlayerState.init(null).copyWith(
              isAudio: audio,
              isHidden: false,
              isPlaying: true,
              currentlyPlaying: entries.first,
              videos: entries,
              playQueue: ListQueue.of(upcoming),
              position: position,
            ),
            body: (_) => ValueListenableBuilder<bool>(
                  valueListenable: replacement,
                  builder: (context, changed, _) =>
                      songRow(changed ? second : first),
                ));
        await openSongMenu(tester);
        expect(current.calls, isEmpty,
            reason: 'A long press must not interrupt the active recording.');
        expect(current.state.currentQueueId, originalIds.first);
        expect(current.state.videos, entries);
        expect(current.state.playQueue.toList(), upcoming);
        expect(current.state.position, position);
        expect(current.state.isPlaying, isTrue);
        expect(current.state.isAudio, audio);
        replacement.value = true;
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey(
            next ? 'music-song-play-next' : 'music-song-add-to-queue')));
        await tester.pumpAndSettle();

        final state = current.state;
        final inserted = state.videos.singleWhere(
            (video) => !originalIds.contains(playbackQueueId(video)));
        expect(current.calls, isEmpty);
        expect(inserted.videoId, first.videoId);
        expect(state.videos.map(playbackQueueId).toSet(), hasLength(4));
        expect(state.videos.where((video) => video.videoId == first.videoId),
            hasLength(3));
        expect(state.currentQueueId, originalIds.first);
        expect(state.currentlyPlaying, same(entries.first));
        expect(state.position, position);
        expect(state.isPlaying, isTrue);
        expect(state.isAudio, audio);
        expect(
            state.playQueue.toList(),
            next
                ? [playbackQueueId(inserted), ...upcoming]
                : [...upcoming, playbackQueueId(inserted)]);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('online song menu queues next into active Downloads',
      (tester) async {
    const position = Duration(seconds: 37);
    final saved = DownloadedVideo(
        videoId: second.videoId,
        title: second.title!,
        profileId: db.profileId,
        lengthSeconds: 60,
        quality: 'best',
        downloadComplete: true,
        audioOnly: true,
        musicMetadata: second.musicMetadata,
        storageUri: 'content://music/playing');
    final tail = saved.copyWith(
        videoId: 'later-file', storageUri: 'content://music/later');
    await tester.runAsync(() async {
      await db.upsertDownload(saved);
      await db.upsertDownload(tail);
    });
    final current = await showSongActions(tester,
        initial: PlayerState.init(null).copyWith(
          isAudio: true,
          isHidden: false,
          isPlaying: true,
          offlineCurrentlyPlaying: saved,
          offlineVideos: [saved, tail],
          playQueue: ListQueue.of([tail.videoId]),
          position: position,
        ));
    current.enqueueZone = await tester.runAsync(() async => Zone.current);

    await openSongMenu(tester);
    final playNext = find.byKey(const ValueKey('music-song-play-next'));
    expect(tester.widget<PopupMenuItem<Object?>>(playNext).enabled, isTrue);
    await tester.tap(playNext);
    await tester.pumpAndSettle();

    final state = current.state;
    expect(state.offlineCurrentlyPlaying, same(saved));
    expect(state.position, position);
    expect(state.isPlaying, isTrue);
    expect(state.playQueue, [first.videoId, tail.videoId]);
    expect(
        state.videos.map(playbackQueueId), [saved.videoId, ...state.playQueue]);
    expect(state.videos.first.explicitMusicDownload,
        musicDownloadFingerprint(saved));
    expect(state.videos.last.explicitMusicDownload,
        musicDownloadFingerprint(tail));
    expect(current.calls, isEmpty);
    expect(current.offlineCalls, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final next in [true, false]) {
    testWidgets(
        'held ${next ? 'Play next' : 'Add to queue'} starts audio when playback is idle',
        (tester) async {
      final initial = PlayerState.init(null);
      final source = PlaylistReference(
          kind: PlaylistSourceKind.public,
          playlistId: 'PLpublic',
          profileId: db.profileId);
      final current = await showSongActions(tester,
          initial: initial,
          body: (_) => songRow(first, recommendationSource: source));
      await openSongMenu(tester);
      await tester.tap(find.byKey(
          ValueKey(next ? 'music-song-play-next' : 'music-song-add-to-queue')));
      await tester.pumpAndSettle();
      expect(current.calls, hasLength(1));
      expect(current.calls.single.videos, [first]);
      expect(current.calls.single.audio, isTrue);
      expect(current.playedRecommendationSource, source);
      // The fake only records a fresh launch. An idle queue has no active
      // decoder or occurrence that needs to be retained.
      expect(current.state.videos, initial.videos);
      expect(current.state.offlineVideos, initial.offlineVideos);
      expect(current.state.position, initial.position);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final next in [true, false]) {
    for (final active in [false, true]) {
      final label = next ? 'Play next' : 'Add to queue';
      testWidgets(
          'download $label resolves a removed or replaced file with ${active ? 'an offline queue' : 'an idle player'}',
          (tester) async {
        final saved = DownloadedVideo(
            videoId: first.videoId,
            title: 'Saved file',
            profileId: db.profileId,
            lengthSeconds: 60,
            quality: 'best',
            downloadComplete: true,
            audioOnly: true,
            musicMetadata: first.musicMetadata,
            storageUri: 'content://music/original');
        final replacement = saved.copyWith(storageUri: 'content://music/new');
        final playing = saved.copyWith(videoId: second.videoId);
        final tail = saved.copyWith(videoId: 'later-file');
        await tester.runAsync(() => db.upsertDownload(saved));
        final initial = PlayerState.init(null);
        final manager = _Downloads();
        final current = await showSongActions(tester,
            initial: active
                ? initial.copyWith(
                    isAudio: true,
                    isHidden: false,
                    isPlaying: true,
                    offlineCurrentlyPlaying: playing,
                    offlineVideos: [playing, tail],
                    playQueue: ListQueue.of([tail.videoId]),
                    position: const Duration(seconds: 21))
                : initial,
            body: (_) => BlocProvider<DownloadManagerCubit>.value(
                value: manager,
                child: Builder(builder: (context) {
                  return TextButton(
                      onPressed: () => MusicLibraryActions.showSongMenu(
                          context, first,
                          downloads: [saved],
                          resolveDownload: () =>
                              db.getDownloadByVideoId(first.videoId)),
                      child: const Text('Song actions'));
                })));
        if (active) {
          current.enqueueZone = await tester.runAsync(() async => Zone.current);
        }
        Future<void> open() async {
          await tester.tap(find.text('Song actions'));
          await tester.pumpAndSettle();
        }

        await open();
        await tester.runAsync(() => db.deleteDownload(saved));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(current.offlineCalls, isEmpty);
        expect(current.state.offlineVideos, active ? [playing, tail] : isEmpty);

        await tester.runAsync(() => db.upsertDownload(saved));
        await open();
        await tester.runAsync(() => db.upsertDownload(replacement));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(manager.verified.single.storageUri, replacement.storageUri);
        expect(current.calls, isEmpty);
        if (active) {
          expect(current.offlineCalls, isEmpty);
          final offline = current.state.offlineVideos;
          expect(
              offline.map((v) => v.videoId),
              next
                  ? [playing.videoId, replacement.videoId, tail.videoId]
                  : [playing.videoId, tail.videoId, replacement.videoId]);
          expect(offline[next ? 1 : 2].storageUri, replacement.storageUri);
          expect(current.state.offlineCurrentlyPlaying, same(playing));
          expect(current.state.position, const Duration(seconds: 21));
        } else {
          final selected = current.offlineCalls.single.single;
          expect(selected.videoId, replacement.videoId);
          expect(selected.storageUri, replacement.storageUri);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  for (final dismissal in ['Back', 'outside']) {
    testWidgets('held song menu $dismissal dismissal preserves playback',
        (tester) async {
      const position = Duration(seconds: 41);
      final before = PlayerState.init(null).copyWith(
        isAudio: true,
        isHidden: false,
        isPlaying: true,
        currentlyPlaying: second,
        videos: [second, first],
        playQueue: ListQueue.of([first.videoId]),
        position: position,
      );
      final current = await showSongActions(tester, initial: before);
      await openSongMenu(tester);
      expect(find.byKey(const ValueKey('music-song-play')), findsOneWidget);
      expect(current.calls, isEmpty);
      expect(current.state.currentQueueId, second.videoId);
      expect(current.state.videos, before.videos);
      expect(current.state.playQueue.toList(), [first.videoId]);
      expect(current.state.position, position);

      if (dismissal == 'Back') {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tapAt(
            tester.getBottomRight(find.byType(Scaffold)) - const Offset(2, 2));
      }
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('music-song-play')), findsNothing);
      expect(current.calls, isEmpty);
      expect(current.state.currentQueueId, second.videoId);
      expect(current.state.currentlyPlaying, same(second));
      expect(current.state.videos, before.videos);
      expect(current.state.playQueue.toList(), [first.videoId]);
      expect(current.state.position, position);
      expect(current.state.isPlaying, isTrue);
      expect(current.state.isAudio, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'holding a recommendation opens song actions and Select song chooses its row',
      (tester) async {
    const tracks = [
      MusicTrack(
          videoId: 'firstsong01', title: 'First song', artists: ['Artist']),
      MusicTrack(
          videoId: 'secondsong2', title: 'Second song', artists: ['Artist']),
    ];
    final changes = ValueNotifier(0);
    addTearDown(changes.dispose);
    const position = Duration(seconds: 17);
    final current = await showSongActions(tester,
        initial: PlayerState.init(null).copyWith(
          isAudio: true,
          isHidden: false,
          currentlyPlaying: first,
          videos: [first],
          position: position,
        ),
        body: (_) => MusicRecommendationCollection(
              title: 'Recommended collection',
              tracks: tracks,
              isCurrent: () => true,
              eligible: (songs) => songs.toList(),
              changes: changes,
            ));
    final row = find.byKey(const ValueKey('music-collection-secondsong2'));
    await tester.ensureVisible(row);
    await tester.longPress(row);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('1 selected'), findsNothing);
    for (final action in ['play', 'play-next', 'add-to-queue']) {
      expect(find.byKey(ValueKey('music-song-$action')), findsOneWidget);
    }
    await tester.tap(find.text('Select song'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    final checkbox =
        find.descendant(of: row, matching: find.byType(MusicSongSelectButton));
    expect(tester.widget<MusicSongSelectButton>(checkbox).selected, isTrue);
    expect(current.calls, isEmpty);
    expect(current.state.position, position);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    await tester.tap(
        find.descendant(of: row, matching: find.byTooltip('Music actions')));
    await tester.pumpAndSettle();
    for (final action in ['play', 'play-next', 'add-to-queue']) {
      expect(find.byKey(ValueKey('music-song-$action')), findsOneWidget);
    }
    expect(current.calls, isEmpty);
    expect(current.offlineCalls, isEmpty);
    expect(current.state.currentlyPlaying, same(first));
    expect(current.state.videos, [first]);
    expect(current.state.position, position);

    await tester.tap(find.byKey(const ValueKey('music-song-play')));
    await tester.pumpAndSettle();
    expect(
        current.resultSongs.map((song) => song.videoId), [tracks[1].videoId]);
    expect(current.calls, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final withMetadata in [false, true]) {
    testWidgets(
        'downloaded audio hold opens song actions without playing, metadata: $withMetadata',
        (tester) async {
      final saved = DownloadedVideo(
          videoId: 'saved-audio',
          title: 'Saved audio',
          author: 'Saved artist',
          lengthSeconds: 180,
          quality: 'audio',
          audioOnly: true,
          downloadComplete: true,
          storageUri: 'content://fixture/saved-audio',
          musicMetadata: withMetadata
              ? const MusicMetadata(
                  title: 'Saved audio', artist: 'Saved artist')
              : null);
      final current = await showDownloadedSong(tester, saved);
      final row = find.byType(CompactVideo);
      expect(tester.widget<CompactVideo>(row).onLongPress, isNotNull);
      await tester.longPress(row);
      await tester.pumpAndSettle();
      for (final action in ['play', 'play-next', 'add-to-queue']) {
        expect(find.byKey(ValueKey('music-song-$action')), findsOneWidget);
      }
      expect(current.calls, isEmpty);
      expect(current.offlineCalls, isEmpty,
          reason: 'Holding the saved row must not execute its normal tap.');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      // Download management remains reachable separately from song playback.
      await tester.tap(find.byTooltip('Downloads'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'Delete'), findsOneWidget);
      expect(current.offlineCalls, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      await tester.longPress(row);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('music-song-play')));
      await tester.pumpAndSettle();
      expect(current.calls, isEmpty);
      expect(current.offlineCalls, hasLength(1));
      expect(current.offlineCalls.single, [saved]);
      expect(current.offlineCalls.single.single, same(saved));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a completed Music download displays its local song cover',
      (tester) async {
    await showDownloadedSong(
        tester,
        DownloadedVideo(
            videoId: 'saved-audio',
            title: 'Saved audio',
            accountId: 'catalog-account',
            lengthSeconds: 180,
            quality: 'audio',
            audioOnly: true,
            downloadComplete: true,
            musicMetadata:
                MusicMetadata(title: 'Song', artist: 'Artist', thumbnails: [
              ImageObject(
                  null, 'https://lh3.googleusercontent.com/cover', 512, 512),
            ])),
        saveSongCover: true);
  });

  for (final (complete, audioOnly) in [
    (false, true),
    (true, false),
    (false, false),
  ]) {
    testWidgets(
        'download row retains its existing hold behavior, complete: $complete, audio: $audioOnly',
        (tester) async {
      final saved = DownloadedVideo(
          videoId: 'ordinary-download',
          title: 'Ordinary download',
          lengthSeconds: 180,
          quality: '720p',
          audioOnly: audioOnly,
          downloadComplete: complete,
          storageUri: 'content://fixture/ordinary-download');
      final current = await showDownloadedSong(tester, saved);
      expect(tester.widget<CompactVideo>(find.byType(CompactVideo)).onLongPress,
          isNull);
      expect(find.byKey(const ValueKey('music-song-play')), findsNothing);
      expect(current.calls, isEmpty);
      expect(current.offlineCalls, isEmpty);
      await tester.tap(find.byTooltip('Downloads'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'Delete'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Pause download'),
          complete ? findsNothing : findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('mounted song actions update after another control saves it',
      (tester) async {
    final library = MusicLibraryService.forProfile(db, db.profileId);
    await show(tester,
        body: const Column(children: [
          MusicLibraryActions(videos: [first], compact: false),
          MusicLibraryActions(videos: [first], compact: false),
        ]));
    expect(find.text('Save song'), findsNWidgets(2));
    await tester.runAsync(() async {
      await tester.tap(find.text('Save song').first);
      await Future.doWhile(() async {
        await tester.pump();
        if (library.contains(MusicLibraryKind.song, first.videoId)) {
          return false;
        }
        await Future<void>.delayed(const Duration(milliseconds: 1));
        return true;
      }).timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(find.text('Save song'), findsNothing);
    expect(find.text('Remove saved song'), findsNWidgets(2));
  });

  testWidgets('phone song popup stays compact and scrolls to lower actions',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await show(tester, body: const MusicLibraryActions(videos: [first]));
    await tester.tap(find.byTooltip('Music actions'));
    await tester.pumpAndSettle();

    final play = find.byKey(const ValueKey('music-song-play'));
    final popup =
        find.ancestor(of: play, matching: find.byType(SingleChildScrollView));
    expect(tester.getSize(popup).width, lessThanOrEqualTo(204));
    expect(tester.getSize(popup).height, lessThanOrEqualTo(448));
    expect(tester.getSize(play).height, greaterThanOrEqualTo(48));

    final download = find.text('Download audio');
    await tester.ensureVisible(download);
    await tester.pumpAndSettle();
    expect(download.hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(download, findsNothing);
  });

  for (final initiallySaved in [false, true]) {
    testWidgets(
        'open song menu preserves its displayed action when saved state changes '
        '(initially saved: $initiallySaved)', (tester) async {
      final library = MusicLibraryService.forProfile(db, db.profileId);
      final entry = MusicLibraryEntry.song(first);
      if (initiallySaved) {
        await tester.runAsync(() => library.save(entry));
      }
      await show(tester, body: const MusicLibraryActions(videos: [first]));
      await tester.tap(find.byTooltip('Music actions'));
      await tester.pumpAndSettle();
      final action = initiallySaved ? 'Remove saved song' : 'Save song';
      expect(find.text(action), findsOneWidget);

      // Another screen can change the same bookmark while this menu is open.
      await tester.runAsync(() => initiallySaved
          ? library.remove(entry.kind, entry.id)
          : library.save(entry));
      await tester.pumpAndSettle();
      expect(find.text(action), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
        await Future.doWhile(() async {
          await Future<void>.delayed(const Duration(milliseconds: 1));
          await tester.pump();
          final button = tester.widget<PopupMenuButton<dynamic>>(
              find.byWidgetPredicate((widget) => widget is PopupMenuButton));
          return !button.enabled;
        }).timeout(const Duration(seconds: 5));
      });
      await tester.pumpAndSettle();
      expect(library.contains(entry.kind, entry.id), !initiallySaved);
    });
  }

  testWidgets('Music explains a Watch download conflict and preserves its row',
      (tester) async {
    expect(await db.getServers(), isEmpty);
    final watch = DownloadedVideo(
        videoId: first.videoId,
        title: 'Watch video',
        profileId: db.profileId,
        downloadComplete: true,
        lengthSeconds: 20,
        quality: '720p');
    await tester.runAsync(() => db.upsertDownload(watch));
    final downloads = _Downloads();
    await show(tester,
        body: BlocProvider<DownloadManagerCubit>.value(
          value: downloads,
          child: const MusicLibraryActions(videos: [first]),
        ));
    await tester.tap(find.byTooltip('Music actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download audio'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();

    final locals = AppLocalizations.of(tester.element(find.byType(Scaffold)))!;
    expect(find.text(locals.musicDownloadVideoConflicts(1)), findsOneWidget);
    expect(downloads.destinationRequests, 0);
    expect(downloads.calls, isEmpty);
    expect(db.getDownloadByVideoId(first.videoId), watch);
  });

  testWidgets('an existing-only picker never enqueues a removed recording',
      (tester) async {
    final existing = DownloadedVideo(
        videoId: first.videoId,
        title: 'Downloaded song',
        profileId: db.profileId,
        downloadComplete: true,
        audioOnly: true,
        lengthSeconds: 20,
        quality: 'audio');
    await tester.runAsync(() => db.upsertDownload(existing));
    final downloads = _Downloads();
    await show(tester,
        body: BlocProvider<DownloadManagerCubit>.value(
          value: downloads,
          child: const MusicLibraryActions(videos: [first]),
        ));
    await tester.tap(find.byTooltip('Music actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download audio'));
    await tester.pumpAndSettle();
    expect(find.text('Download'), findsOneWidget);
    await tester.runAsync(() => db.deleteDownload(existing));
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    expect(downloads.calls, isEmpty);
    expect(downloads.destinationRequests, 0);
    expect(find.text('No songs were added to the download queue.'),
        findsOneWidget);
  });

  testWidgets(
      'Music identifies an existing full recording after an edited download request',
      (tester) async {
    await tester.runAsync(() =>
        db.saveSetting(SettingsValue(useSponsorBlockSettingName, 'true')));
    final full = DownloadedVideo(
        videoId: first.videoId,
        title: 'Original',
        audioOnly: true,
        musicMetadata: first.musicMetadata,
        downloadComplete: true,
        lengthSeconds: 20,
        quality: 'audio');
    await tester.runAsync(() => db.upsertDownload(full));
    await show(tester,
        body: BlocProvider<DownloadManagerCubit>.value(
            value: _Downloads(acceptsDownload: false),
            child: const MusicLibraryActions(videos: [first])));
    await tester.tap(find.byTooltip('Music actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download audio'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    final locals = AppLocalizations.of(tester.element(find.byType(Scaffold)))!;
    expect(find.text(locals.downloadExistingSponsorChoice(1)), findsOneWidget);
    expect(db.getDownloadByVideoId(first.videoId)?.toJson(), full.toJson());
  });

  for (final action in ['Save song', 'Save to playlist', 'Download audio']) {
    testWidgets('open $action menu keeps the track it was opened for',
        (tester) async {
      final videos = ValueNotifier<List<Video>>([first]);
      addTearDown(videos.dispose);
      final downloads = _Downloads();
      final library = MusicLibraryService.forProfile(db, db.profileId);
      if (action == 'Download audio') {
        await saveDownloadAccount(tester);
        await tester.runAsync(() =>
            db.saveSetting(SettingsValue(useSponsorBlockSettingName, 'true')));
        await tester.runAsync(() => MusicDownloadFormat.opus.save(db));
      }
      await show(tester,
          body: BlocProvider<DownloadManagerCubit>.value(
            value: downloads,
            child: ValueListenableBuilder<List<Video>>(
              valueListenable: videos,
              builder: (context, value, _) =>
                  MusicLibraryActions(videos: value),
            ),
          ));
      await tester.tap(find.byTooltip('Music actions'));
      await tester.pumpAndSettle();

      // A media notification or incoming link can change the player track.
      videos.value = [second];
      await tester.pumpAndSettle();
      expect(find.text(action), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
        if (action == 'Save to playlist') {
          expect(find.text('Watch Later'), findsOneWidget);
          await tester.tap(find.text('Watch Later'));
        }
        if (action == 'Download audio') {
          final sponsorChoice = find.widgetWithText(
              CheckboxListTile, 'Remove SponsorBlock segments');
          expect(tester.widget<CheckboxListTile>(sponsorChoice).value, isTrue);
          await tester.tap(sponsorChoice);
          await tester.pumpAndSettle();
          await tester.tap(find.byType(DropdownButton<MusicOfflineQuality>));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Data saver').hitTestable().last);
          await tester.pumpAndSettle();
          await tester.tap(find.text('Download on Wi-Fi only'));
          await tester.pumpAndSettle();
          await tester.tap(find.byType(DropdownButton<int>));
          await tester.pumpAndSettle();
          await tester.tap(find.text('M4A (AAC)').hitTestable().last);
          await tester.pumpAndSettle();
          expect(find.text('Save as Opus'), findsOneWidget);
          expect(find.text('Download').hitTestable(), findsOneWidget);
          await tester.tap(find.text('Download'));
          await tester.pumpAndSettle();
        }
        final wait = Stopwatch()..start();
        while (!tester
            .widget<PopupMenuButton<dynamic>>(
                find.byWidgetPredicate((widget) => widget is PopupMenuButton))
            .enabled) {
          if (wait.elapsed >= const Duration(seconds: 5)) {
            throw TimeoutException('Music action did not finish: $action');
          }
          await Future<void>.delayed(const Duration(milliseconds: 1));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();

      if (action == 'Save song') {
        expect(library.entries.map((entry) => entry.id), [first.videoId]);
      } else if (action == 'Save to playlist') {
        expect(
            service
                .getLocalPlaylists()
                .first
                .videos
                .map((video) => video.videoId),
            [first.videoId]);
      } else {
        expect(downloads.calls.map((call) => call.id), [first.videoId]);
        expect(downloads.calls.single.container, DownloadContainer.mp4);
        expect(downloads.calls.single.quality, highestAudioDownloadQuality);
        expect(
            downloads.calls.single.musicPolicy,
            const MusicOfflinePolicy(
                quality: MusicOfflineQuality.dataSaver,
                wifiOnly: true,
                removeSponsorSegments: false));
      }
    });
  }

  testWidgets('open remove menu keeps its original local playlist and song',
      (tester) async {
    await tester.runAsync(() async {
      final session = MusicLibrarySession(app);
      await session.createPlaylist('First list', [first, second]);
      await session.createPlaylist('Second list', [first, second]);
    });
    final playlists = service.getLocalPlaylists();
    final firstList =
        playlists.singleWhere((playlist) => playlist.title == 'First list');
    final secondList =
        playlists.singleWhere((playlist) => playlist.title == 'Second list');
    final firstId = firstList.playlistId;
    final secondId = secondList.playlistId;
    final target =
        ValueNotifier((playlistId: firstId, video: firstList.videos.first));
    addTearDown(target.dispose);
    await show(tester,
        body: ValueListenableBuilder<({String playlistId, Video video})>(
            valueListenable: target,
            builder: (context, value, _) => MusicLibraryActions(
                videos: [value.video], localPlaylistId: value.playlistId)));
    await tester.tap(find.byTooltip('Music actions'));
    await tester.pumpAndSettle();
    target.value = (playlistId: secondId, video: secondList.videos.last);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Remove from playlist'));
      await tester.pumpAndSettle();
      await Future.doWhile(() async {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        return service
                .getLocalPlaylists()
                .singleWhere(
                  (playlist) => playlist.playlistId == firstId,
                )
                .videos
                .length !=
            1;
      }).timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    final remaining = service.getLocalPlaylists();
    expect(
        remaining
            .singleWhere((playlist) => playlist.playlistId == firstId)
            .videos
            .map((video) => video.videoId),
        [second.videoId]);
    expect(
        remaining
            .singleWhere((playlist) => playlist.playlistId == secondId)
            .videos
            .map((video) => video.videoId),
        [first.videoId, second.videoId]);
  });

  Future<void> waitForSaveFlow(
    WidgetTester tester,
    bool Function() ready,
    String description,
  ) async {
    const timeout = Duration(seconds: 5);
    final elapsed = Stopwatch()..start();
    // Let the real database queue progress between fake-clock frames.
    while (!ready() && elapsed.elapsed < timeout) {
      await tester.pump(const Duration(milliseconds: 16));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 1)));
    }
    expect(ready(), isTrue, reason: '$description did not finish in $timeout');
  }

  Future<void> saveAndWait(
      WidgetTester tester, Finder choice, bool Function() saved) async {
    const timeout = Duration(seconds: 5);
    final dialog = find.byType(AlertDialog);
    await tester.runAsync(() => tester.tap(choice));
    await waitForSaveFlow(
        tester, () => saved() && dialog.evaluate().isEmpty, 'Playlist save');
    expect(dialog, findsNothing);
    await tester.pumpAndSettle(const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate, timeout);
  }

  Playlist storedPlaylist(String id) =>
      service.getLocalPlaylists().singleWhere((item) => item.playlistId == id);

  Finder membershipRow(String id) =>
      find.byKey(ValueKey(('music-playlist-membership', id)));

  testWidgets(
      'adding selected downloads pins the exact file in a catalog queue',
      (tester) async {
    final file = DownloadedVideo(
        videoId: second.videoId,
        title: second.title!,
        profileId: db.profileId,
        lengthSeconds: 90,
        quality: 'best',
        downloadComplete: true,
        audioOnly: true,
        musicMetadata: second.musicMetadata);
    await tester.runAsync(() => db.upsertDownload(file));
    final fingerprint = musicDownloadFileFingerprint(file, 'a0' * 32)!;
    var completed = 0;
    final current = await showSongActions(tester,
        initial: playingPlaylist(),
        body: (_) => MusicSongSelectionBar(
            selected: [second.copyWith(explicitMusicDownload: fingerprint)],
            allSelected: false,
            onToggleAll: null,
            onClose: () => completed++,
            isCurrent: () => true,
            resolveDownloads: (_) => [file]));
    current.enqueueZone = await tester.runAsync(() async => Zone.current);
    final actions = find.byTooltip('Actions for selected songs');
    await tester.tap(actions);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add to queue'));
    await waitForSaveFlow(tester, () => completed == 1, 'Queue insertion');
    final state = current.state;
    expect(state.videos, hasLength(3));
    final added = state.videos.last;
    expect(added.videoId, second.videoId);
    expect(added.explicitMusicDownload, fingerprint);
    expect(state.playQueue, [second.videoId, playbackQueueId(added)]);
    expect(state.currentlyPlaying, same(first));
    expect(state.position, const Duration(seconds: 37));
    expect(current.calls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<void> openMembershipEditor(WidgetTester tester) async {
    await showSongActions(tester);
    await openSongMenu(tester);
    await tester.tap(find.text('Manage song playlists'));
    await tester.pumpAndSettle();
  }

  Future<void> applyMemberships(WidgetTester tester, String message) async {
    await tester.runAsync(() async {
      await tester.tap(find.text('Apply changes'));
      await Future.doWhile(() async {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        await tester.pump();
        return find.text(message).evaluate().isEmpty;
      }).timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(find.text(message), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  }

  testWidgets(
      'song actions edit several memberships and preserve unselected copies',
      (tester) async {
    final ids = (await tester.runAsync(() async => (
          remove: (await service.createLocalPlaylistWithEntries(
              'Remove from here', [first, second, first]))!,
          add: (await service
              .createLocalPlaylistWithEntries('Add here', [second]))!,
          keep: (await service
              .createLocalPlaylistWithEntries('Leave as is', [first, first]))!,
        )))!;
    final removeBefore = storedPlaylist(ids.remove);
    final addBefore = storedPlaylist(ids.add);
    final keepBefore = storedPlaylist(ids.keep);
    await openMembershipEditor(tester);

    expect(find.text('3 songs · 2 copies of this song'), findsOneWidget);
    expect(find.text('1 song · No copies of this song'), findsOneWidget);
    expect(
      find.text(
          'Checking a playlist adds one copy. Unchecking it removes every copy of this song.'),
      findsOneWidget,
    );
    expect(
        tester.widget<CheckboxListTile>(membershipRow(ids.remove)).value, true);
    expect(
        tester.widget<CheckboxListTile>(membershipRow(ids.add)).value, false);

    await tester.tap(membershipRow(ids.keep));
    await tester.pumpAndSettle();
    await tester.tap(membershipRow(ids.keep));
    await tester.pumpAndSettle();
    final apply = find.widgetWithText(FilledButton, 'Apply changes');
    expect(tester.widget<FilledButton>(apply).onPressed, isNull);

    await tester.tap(membershipRow(ids.remove));
    await tester.pumpAndSettle();
    await tester.tap(membershipRow(ids.add));
    await tester.pumpAndSettle();
    await applyMemberships(tester, 'Updated 2 playlists.');

    final removed = storedPlaylist(ids.remove);
    expect(jsonEncode(removed.videos), jsonEncode([removeBefore.videos[1]]));
    expect(removed.videoCount, 1);
    final added = storedPlaylist(ids.add);
    expect(added.videos.map((video) => video.videoId),
        [second.videoId, first.videoId]);
    expect(jsonEncode(added.videos.first), jsonEncode(addBefore.videos.single));
    expect(added.videos.last.indexId, isNotNull);
    expect(added.videoCount, 2);
    expect(jsonEncode(storedPlaylist(ids.keep)), jsonEncode(keepBefore));
  });

  testWidgets('membership apply reports playlists locked or deleted meanwhile',
      (tester) async {
    final ids = (await tester.runAsync(() async => (
          locked: (await service
              .createLocalPlaylistWithEntries('Could be locked', [first]))!,
          deleted: (await service
              .createLocalPlaylistWithEntries('Could be deleted', []))!,
          available: (await service
              .createLocalPlaylistWithEntries('Available list', [second]))!,
        )))!;
    final availableBefore = storedPlaylist(ids.available);
    await openMembershipEditor(tester);
    for (final id in [ids.locked, ids.deleted, ids.available]) {
      await tester.tap(membershipRow(id));
      await tester.pumpAndSettle();
    }

    await tester.runAsync(() async {
      final locked =
          PlaylistReference.forPlaylist(storedPlaylist(ids.locked), db);
      expect(
          await service.setLocalPlaylistEditLocked(locked,
              locked: true, isCurrent: () => true),
          isTrue);
      await service.deleteUserPlaylist(ids.deleted);
    });
    final lockedBefore = storedPlaylist(ids.locked);

    await applyMemberships(
        tester,
        'Updated 1 playlist.\n'
        'Could not update 2 playlists because they were locked or unavailable.');

    expect(jsonEncode(storedPlaylist(ids.locked)), jsonEncode(lockedBefore));
    expect(service.getLocalPlaylists().map((playlist) => playlist.playlistId),
        isNot(contains(ids.deleted)));
    final available = storedPlaylist(ids.available);
    expect(jsonEncode(available.videos.first),
        jsonEncode(availableBefore.videos.single));
    expect(available.videos.last.videoId, first.videoId);
  });

  testWidgets('profile switch discards a drafted song membership',
      (tester) async {
    final profileId = db.profileId;
    await openMembershipEditor(tester);
    await tester.tap(membershipRow(localWatchLaterId));
    await tester.pumpAndSettle();
    final next =
        (await tester.runAsync(() => db.createProfile('Another person')))!;
    await tester.runAsync(() => db.useProfile(next.id));
    app.profileChanged(next.id);
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(storedPlaylist(localWatchLaterId).videos, isEmpty);
    expect(
        service
            .getLocalPlaylists(database: db.forProfile(profileId))
            .single
            .videos,
        isEmpty);
  });

  testWidgets(
    'skip duplicates appends only new songs to a partly matching destination',
    (tester) async {
      await tester.runAsync(
        () => service.addVideoToPlaylist(
          localWatchLaterId,
          first.videoId,
          video: first,
        ),
      );
      await show(tester);
      await tester.tap(find.text('Save to playlist'));
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('Watch Later')));
      await tester.pumpAndSettle();
      expect(find.text('Duplicate songs'), findsOneWidget);
      await saveAndWait(tester, find.text('Skip duplicates'),
          () => service.getLocalPlaylists().first.videos.length == 2);
      expect(
        service.getLocalPlaylists().first.videos.map((video) => video.videoId),
        [first.videoId, second.videoId],
      );
    },
  );

  testWidgets(
      'skip duplicates saves Music details on an existing playlist video',
      (tester) async {
    await tester.runAsync(() async {
      await service.addVideoToPlaylist(localWatchLaterId, first.videoId,
          video: first.copyWith(
              title: 'Original video title', musicMetadata: null));
      await service.addVideoToPlaylist(localWatchLaterId, second.videoId,
          video: second.copyWith(musicMetadata: null));
    });
    final session = MusicLibrarySession(app);
    final original = storedPlaylist(localWatchLaterId);
    expect(session.library.isMusicPlaylist(original), isFalse);
    await show(tester,
        body: const MusicLibraryActions(videos: [first], compact: false));
    await tester.tap(find.text('Save to playlist'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(find.text('Watch Later')));
    await tester.pumpAndSettle();
    expect(find.text('Duplicate songs'), findsOneWidget);
    await saveAndWait(
      tester,
      find.text('Skip duplicates'),
      () =>
          storedPlaylist(localWatchLaterId).videos.first.musicMetadata != null,
    );

    final playlist = storedPlaylist(localWatchLaterId);
    expect(session.library.isMusicPlaylist(playlist), isTrue);
    expect(playlist.videos.map((video) => video.indexId),
        original.videos.map((video) => video.indexId));
    expect(playlist.videos.first.title, original.videos.first.title);
    expect(playlist.videos.first.musicMetadata?.toJson(),
        first.musicMetadata!.toJson());
    expect(playlist.videos.last, original.videos.last);
  });

  testWidgets(
    'destinations show song counts and move latest edits to the top',
    (tester) async {
      const older = Playlist(
        title: 'Older list',
        playlistId: 'local:older',
        author: '',
        videoCount: 1,
        updated: 12,
        videos: [first],
      );
      const newer = Playlist(
        title: 'Newer list',
        playlistId: 'local:newer',
        author: '',
        videoCount: 2,
        updated: 24,
        videos: [first, second],
      );
      await tester.runAsync(
        () => db.saveSetting(
          SettingsValue(
            localPlaylistsSetting,
            jsonEncode([older.toJson(), newer.toJson()]),
          ),
        ),
      );
      await show(tester,
          body: const MusicLibraryActions(videos: [second], compact: false));
      final save = find.text('Save to playlist');
      final olderTitle = find.text('Older list');
      final newerTitle = find.text('Newer list');
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('0 songs'), findsOneWidget);
      expect(find.text('1 song'), findsOneWidget);
      expect(find.text('2 songs'), findsOneWidget);
      expect(
        tester.getTopLeft(newerTitle).dy,
        lessThan(tester.getTopLeft(olderTitle).dy),
      );

      await saveAndWait(
        tester,
        olderTitle,
        () =>
            service
                .getLocalPlaylists()
                .singleWhere(
                    (playlist) => playlist.playlistId == older.playlistId)
                .videos
                .length ==
            2,
      );
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('2 songs'), findsNWidgets(2));
      expect(
        tester.getTopLeft(olderTitle).dy,
        lessThan(tester.getTopLeft(newerTitle).dy),
      );
    },
  );

  testWidgets(
    'an all-duplicate selection can cancel, skip or add a new entry',
    (tester) async {
      await tester.runAsync(
        () => service.addVideoToPlaylist(
          localWatchLaterId,
          first.videoId,
          video: first,
        ),
      );
      Playlist watchLater() => service.getLocalPlaylists().first;
      final original = watchLater();
      final storedPlaylists = db.getSettings(localPlaylistsSetting)?.value;
      await show(tester,
          body: const MusicLibraryActions(videos: [first], compact: false));
      final save = find.text('Save to playlist');
      final destination = find.text('Watch Later');
      final destinationRow =
          find.ancestor(of: destination, matching: find.byType(ListTile));

      Future<void> chooseDestination() async {
        await tester.runAsync(() => tester.tap(destination));
        await tester.pumpAndSettle();
        expect(find.text('Duplicate songs').hitTestable(), findsOneWidget);
      }

      await tester.tap(save);
      await tester.pumpAndSettle();
      await chooseDestination();
      await tester.tap(find.text('Cancel').hitTestable());
      await waitForSaveFlow(
          tester,
          () => tester
              .widgetList<ListTile>(destinationRow)
              .any((row) => row.enabled),
          'Duplicate confirmation cancellation');
      await tester.pumpAndSettle();
      expect(destination.hitTestable(), findsOneWidget);
      expect(db.getSettings(localPlaylistsSetting)?.value, storedPlaylists);

      await chooseDestination();
      final unchangedMessage = find.text('No songs added');
      await saveAndWait(tester, find.text('Skip duplicates'),
          () => unchangedMessage.evaluate().isNotEmpty);
      expect(unchangedMessage, findsOneWidget);
      expect(db.getSettings(localPlaylistsSetting)?.value, storedPlaylists);

      await tester.tap(save);
      await tester.pumpAndSettle();
      await chooseDestination();
      await saveAndWait(tester, find.text('Add anyway'),
          () => watchLater().videos.length == 2);
      final entries = watchLater().videos;
      expect(entries.map((video) => video.videoId), [
        first.videoId,
        first.videoId,
      ]);
      expect(jsonEncode(entries.first), jsonEncode(original.videos.single));
      expect(playbackQueueId(entries.first),
          playbackQueueId(original.videos.single));
      expect(entries.last.indexId, isNotEmpty);
      expect(entries.last.indexId, isNot(entries.first.indexId));
    },
  );

  testWidgets(
    'playlist picker sorts by track count and recent update with stable ties',
    (tester) async {
      const largest = Playlist(
        title: 'Larger list',
        playlistId: 'local:larger',
        author: '',
        videoCount: 2,
        updated: 12,
        videos: [first, second],
      );
      const newest = Playlist(
        title: 'Recent list',
        playlistId: 'local:recent',
        author: '',
        videoCount: 1,
        updated: 24,
        videos: [first],
      );
      final locked = largest.copyWith(
        title: 'Locked list',
        playlistId: 'local:locked',
        updated: newest.updated,
        localEditLocked: true,
      );
      await tester.runAsync(
        () => db.saveSetting(
          SettingsValue(
            localPlaylistsSetting,
            jsonEncode([largest.toJson(), newest.toJson(), locked.toJson()]),
          ),
        ),
      );
      await show(
        tester,
        body: const MusicLibraryActions(videos: [second], compact: false),
      );
      await tester.tap(find.text('Save to playlist'));
      await tester.pumpAndSettle();

      final recentSort = find.widgetWithText(ChoiceChip, 'Recently updated');
      final countSort = find.widgetWithText(ChoiceChip, 'Track count');
      final rows = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(ListTile),
      );
      Iterable<String?> titles() => tester
          .widgetList<ListTile>(rows)
          .map((tile) => (tile.title as Text).data);

      expect(tester.widget<ChoiceChip>(recentSort).selected, isTrue);
      expect(titles(),
          ['Recent list', 'Locked list', 'Larger list', 'Watch Later']);

      await tester.tap(countSort);
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(countSort).selected, isTrue);
      expect(titles(),
          ['Larger list', 'Locked list', 'Recent list', 'Watch Later']);
      expect(find.widgetWithText(ListTile, '2 songs'), findsOneWidget);
      expect(find.widgetWithText(ListTile, '1 song'), findsOneWidget);
      expect(find.widgetWithText(ListTile, '0 songs'), findsOneWidget);
      final lockedRow = find.widgetWithText(ListTile, 'Locked list');
      expect(tester.widget<ListTile>(lockedRow).enabled, isFalse);
      await tester.tap(lockedRow);
      await tester.pumpAndSettle();
      expect(find.text('Duplicate songs'), findsNothing);

      await tester.tap(find.text('Larger list'));
      await tester.pumpAndSettle();
      expect(find.text('Duplicate songs'), findsOneWidget);
      await tester.tap(find.text('Cancel').hitTestable());
      await waitForSaveFlow(
        tester,
        () => tester
            .widgetList<ChoiceChip>(recentSort)
            .any((chip) => chip.onSelected != null),
        'Playlist destination sort after duplicate review',
      );
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(countSort).selected, isTrue);

      await tester.tap(recentSort.hitTestable());
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(recentSort).selected, isTrue);
      expect(titles(),
          ['Recent list', 'Locked list', 'Larger list', 'Watch Later']);
    },
  );

  testWidgets('new destinations can keep repeated songs in selection order', (
    tester,
  ) async {
    await show(
      tester,
      body: const MusicLibraryActions(
          videos: [second, first, second], compact: false),
    );
    await tester.tap(find.text('Save to playlist'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create new playlist'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Repeated songs');
    final add = find.widgetWithText(TextButton, 'Add');
    await tester.runAsync(() => tester.tap(add));
    await tester.pumpAndSettle();
    expect(find.text('Duplicate songs').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Cancel').hitTestable());
    await waitForSaveFlow(
        tester,
        () =>
            tester.widgetList<TextButton>(add).any((button) => button.enabled),
        'Duplicate confirmation cancellation');
    await tester.pumpAndSettle();
    expect(find.text('Repeated songs'), findsOneWidget);
    expect(service.getLocalPlaylists(), hasLength(1));

    await tester.runAsync(() => tester.tap(add));
    await tester.pumpAndSettle();
    expect(find.text('Duplicate songs').hitTestable(), findsOneWidget);
    Playlist? created() => service
        .getLocalPlaylists()
        .where((playlist) => playlist.title == 'Repeated songs')
        .firstOrNull;
    await saveAndWait(
        tester, find.text('Add anyway'), () => created()?.videos.length == 3);
    final entries = created()!.videos;
    expect(entries.map((video) => video.videoId), [
      second.videoId,
      first.videoId,
      second.videoId,
    ]);
    expect(entries.map((video) => video.indexId).toSet(), hasLength(3));
  });

  for (final switchProfile in [false, true]) {
    testWidgets(
        'covered save closes only its own dialog (profile change=$switchProfile)',
        (tester) async {
      final paused = _PausedLibrary();
      service = paused;
      await show(tester,
          body: Navigator(
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (_) =>
                      const Scaffold(body: Text('Nested library')))));
      final page = tester.element(find.text('Nested library'));
      final navigator = Navigator.of(page);
      bool? saved;
      unawaited(MusicLibraryActions.save(page, [first, second])
          .then<void>((result) => saved = result));
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('Watch Later')));
      await tester.pump();
      expect(paused.appendStarted.isCompleted, isTrue);

      final newer = showDialog<Object?>(
          context: page,
          useRootNavigator: false,
          builder: (_) => const AlertDialog(title: Text('New dialog')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final cover = ModalRoute.of(tester.element(find.text('New dialog')))!;
      if (switchProfile) {
        final next = (await tester.runAsync(() => db.createProfile('Other')))!;
        await tester.runAsync(() => db.useProfile(next.id));
        app.profileChanged(next.id);
        await tester.pump();
      }
      paused.release.complete();
      await waitForSaveFlow(
          tester, () => saved != null || !cover.isCurrent, 'Covered save');
      expect(cover.isCurrent, isTrue);
      expect(saved, !switchProfile);
      expect(storedPlaylist(localWatchLaterId).videos.map((v) => v.videoId),
          switchProfile ? isEmpty : [first.videoId, second.videoId]);
      navigator.pop(42);
      await tester.pumpAndSettle();
      expect(await newer, 42);
      expect(navigator.canPop(), isFalse);
    });
  }

  testWidgets('switching profiles dismisses both save and duplicate dialogs', (
    tester,
  ) async {
    final original = db.profileId;
    await tester.runAsync(
      () => service.addVideoToPlaylist(
        localWatchLaterId,
        first.videoId,
        video: first,
      ),
    );
    await show(tester);
    await tester.tap(find.text('Save to playlist'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Watch Later'));
    await tester.pumpAndSettle();
    expect(find.text('Duplicate songs'), findsOneWidget);
    final next = (await tester.runAsync(
      () => db.createProfile('Another person'),
    ))!;
    await tester.runAsync(() => db.useProfile(next.id));
    app.profileChanged(next.id);
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(service.getLocalPlaylists().first.videos, isEmpty);
    expect(
      service
          .getLocalPlaylists(database: db.forProfile(original))
          .first
          .videos
          .single
          .videoId,
      first.videoId,
    );
  });

  testWidgets('media Save picker shows and saves the captured Music song',
      (tester) async {
    await show(tester,
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => MusicLibraryActions.savePlaybackEntry(
                context, first,
                deviceTrack: null, isCurrent: () => true),
            child: const Text('Open picker'),
          ),
        ));
    await tester.tap(find.text('Open picker'));
    await tester.pumpAndSettle();
    expect(find.text('First song'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.text('Watch Later'));
      await Future.doWhile(() async {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        return service.getLocalPlaylists().first.videos.isEmpty;
      }).timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(
        service.getLocalPlaylists().first.videos.single.videoId, first.videoId);
  });

  testWidgets('profile switch dismisses owned save and create controls',
      (tester) async {
    await show(tester);
    await tester.tap(find.text('Save to playlist'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create new playlist'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Old profile album');
    final next =
        (await tester.runAsync(() => db.createProfile('Another person')))!;
    await tester.runAsync(() => db.useProfile(next.id));
    app.profileChanged(next.id);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(service.getLocalPlaylists(), hasLength(1));
    expect(service.getLocalPlaylists().first.videos, isEmpty);
  });

  for (final action in [
    'Save to playlist',
    'Manage song playlists',
    'Download audio'
  ]) {
    testWidgets('Android Back cancels $action before the player queue', (
      tester,
    ) async {
      final downloads = _Downloads();
      final saving = action == 'Save to playlist';
      if (action == 'Download audio') await saveDownloadAccount(tester);
      if (saving) {
        await tester.runAsync(
          () => service.addVideoToPlaylist(
            localWatchLaterId,
            first.videoId,
            video: first,
          ),
        );
      }
      await show(
        tester,
        body: BlocProvider<DownloadManagerCubit>.value(
          value: downloads,
          child: MusicLibraryActions(
            videos:
                action == 'Manage song playlists' ? [first] : [first, second],
            compact: false,
            inPlayer: true,
          ),
        ),
      );
      var queueBacks = 0;
      bool queueBack(bool stopped, RouteInfo info) {
        queueBacks++;
        return true;
      }

      BackButtonInterceptor.add(
        queueBack,
        zIndex: 4,
        ifNotYetIntercepted: true,
      );
      addTearDown(() => BackButtonInterceptor.remove(queueBack));
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      final options = action == 'Download audio'
          ? find.byType(DropdownButton<int>)
          : find.text('Watch Later');
      expect(options.hitTestable(), findsOneWidget);
      Future<void> back() async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          SystemChannels.navigation.name,
          SystemChannels.navigation.codec.encodeMethodCall(
            const MethodCall('popRoute'),
          ),
          null,
        );
        await tester.pumpAndSettle();
      }

      if (action != 'Manage song playlists') {
        await tester.tap(options.hitTestable());
        await tester.pumpAndSettle();
        final choices =
            find.text(saving ? 'Duplicate songs' : 'M4A (AAC)').hitTestable();
        expect(choices, findsOneWidget);
        await back();
        expect(choices, findsNothing);
        expect(options.hitTestable(), findsOneWidget);
        expect(queueBacks, 0);
      }
      await back();
      expect(options, findsNothing);
      expect(find.text(action).hitTestable(), findsOneWidget);
      expect(queueBacks, 0);
      expect(
        service.getLocalPlaylists().first.videos,
        hasLength(saving ? 1 : 0),
      );
      expect(downloads.calls, isEmpty);
    });
  }

  for (final (acceptsDownload, message) in [
    (false, 'No songs were added to the download queue.'),
    (true, '1 song added to the download queue.'),
  ]) {
    testWidgets(
        'reports the outcome of queuing an audio download ($acceptsDownload)',
        (tester) async {
      await saveDownloadAccount(tester);
      final downloads = _Downloads(acceptsDownload: acceptsDownload);
      await show(tester,
          body: BlocProvider<DownloadManagerCubit>.value(
            value: downloads,
            child: const MusicLibraryActions(videos: [first]),
          ));
      await tester.tap(find.byTooltip('Music actions'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('Download audio'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Download'));
        await Future.doWhile(() async {
          await Future<void>.delayed(const Duration(milliseconds: 1));
          await tester.pump();
          return find.text(message).evaluate().isEmpty;
        }).timeout(const Duration(seconds: 5));
      });
      expect(downloads.calls.single.id, first.videoId);
      final plan = downloads.calls.single.sourcePlan!;
      expect(plan.accountAt(db, plan.startIndex)?.accountId,
          downloadAccount.accountId);
      expect(find.text(message), findsOneWidget);
    });
  }

  testWidgets(
      'TV hides audio downloads and does not require a download manager',
      (tester) async {
    app_globals.isTv = true;
    await show(tester);
    expect(find.text('Download audio'), findsNothing);
    final context = tester.element(find.byType(MusicLibraryActions));
    expect(await MusicLibraryActions.download(context, [first]), 0);
  });

  testWidgets(
      'a menu opened before a profile switch cannot save into the new profile',
      (tester) async {
    await show(tester, compact: true);
    await tester.tap(find.byTooltip('Music actions'));
    await tester.pumpAndSettle();
    final next =
        (await tester.runAsync(() => db.createProfile('Another person')))!;
    await tester.runAsync(() => db.useProfile(next.id));
    app.profileChanged(next.id);
    await tester.pumpAndSettle();
    expect(find.text('Save to playlist'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    expect(service.getLocalPlaylists().first.videos, isEmpty);
  });
}
