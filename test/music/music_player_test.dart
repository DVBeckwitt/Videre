import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui'
    show ImageByteFormat, PictureRecorder, PointerDeviceKind, SemanticsAction;

import 'package:audio_session/audio_session.dart';
import 'package:auto_route/auto_route.dart';
import 'package:back_button_interceptor/back_button_interceptor.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/content_filter/community_filter.dart';
import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/download_source_plan.dart';
import 'package:clipious/downloads/models/download_playback_provenance.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/models/music_offline_policy.dart';
import 'package:clipious/downloads/services/download_playback_source.dart';
import 'package:clipious/downloads/services/explicit_music_download.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/media_handler.dart';
import 'package:clipious/music/models/device_playlist_track.dart';
import 'package:clipious/music/models/local_music_track.dart';
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_artist_page.dart';
import 'package:clipious/music/models/music_catalog_search.dart';
import 'package:clipious/music/models/music_content_advisory.dart';
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/music/models/music_cover_corners.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_lyrics.dart';
import 'package:clipious/music/models/music_lyrics_match.dart';
import 'package:clipious/music/services/cached_music.dart';
import 'package:clipious/music/services/music_artwork_cache.dart';
import 'package:clipious/music/services/lrc_lyrics.dart';
import 'package:clipious/music/services/music_lyrics_corrections.dart';
import 'package:clipious/music/models/music_player_appearance.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/views/components/music_selection_feedback.dart';
import 'package:clipious/music/views/components/music_selection_row.dart'
    show selectMusicRow;
import 'package:clipious/music/views/components/previous_music_queue_action.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/services/local_music_library.dart';
import 'package:clipious/music/services/local_music_lyrics_authoring.dart';
import 'package:clipious/music/services/music_community_cover_preferences.dart';
import 'package:clipious/music/services/music_community_cover_cache.dart';
import 'package:clipious/music/views/components/music_lyrics_button.dart';
import 'package:clipious/music/views/components/music_lyrics_reader.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/services/music_lyrics_preferences.dart';
import 'package:clipious/music/services/music_passage_bookmarks.dart';
import 'package:clipious/music/services/music_offline_lyrics.dart';
import 'package:clipious/music/services/music_prefetch_network_policy.dart';
import 'package:clipious/music/services/music_lyrics_reader_preferences.dart';
import 'package:clipious/music/services/music_waveform.dart';
import 'package:clipious/music/services/music_queue_preparation.dart';
import 'package:clipious/music/views/components/community_music_artwork.dart';
import 'package:clipious/music/views/components/music_mini_player.dart';
import 'package:clipious/music/views/components/music_playback_artwork.dart';
import 'package:clipious/music/views/components/music_player.dart';
import 'package:clipious/music/views/components/music_player_artwork.dart';
import 'package:clipious/music/views/components/music_player_background.dart';
import 'package:clipious/music/views/components/music_player_scrubber.dart';
import 'package:clipious/music/views/components/music_word_timed_lyric_line.dart';
import 'package:clipious/music/views/screens/music.dart';
import 'package:clipious/music/views/screens/music_library.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/player/models/local_music_playback.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/music_ab_repeat.dart';
import 'package:clipious/player/models/music_selection_feedback.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/player/models/music_audio_quality.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/player/models/playback_session_persistence.dart';
import 'package:clipious/player/models/recording_playback_failure.dart';
import 'package:clipious/player/states/audio_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/expanded_player.dart';
import 'package:clipious/player/views/components/player.dart';
import 'package:clipious/player/views/components/player_controls.dart';
import 'package:clipious/player/models/sleep_timer.dart';
import 'package:clipious/player/views/tablet/expanded_player.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/router.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/models/theme_palette.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/views/screens/instances.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/motion.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/views/components/selected_server.dart';
import 'package:clipious/utils/views/components/thumbnail.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/caption.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/video_transcript.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/views/components/info.dart';
import 'package:clipious/videos/views/components/video_share_button.dart';
import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/gestures.dart'
    show kDoubleTapMinTime, kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart' as cache;
import 'package:flutter_test/flutter_test.dart';

import '../player/held_music_preparer.dart';
import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';
import 'music_recommendation_playability_fixture.dart';

class _OfflineArtworkCache extends Fake
    implements MusicArtworkCache, cache.BaseCacheManager {
  @override
  void trackProfile(String profile) => expect(profile, db.profileId);

  @override
  cache.BaseCacheManager catalogManager(String profileId) => this;

  @override
  Stream<cache.FileResponse> getFileStream(String url,
          {String? key,
          Map<String, String>? headers,
          bool withProgress = false}) =>
      const Stream.empty();
}

class _CountingQueueMetadata extends MusicMetadata {
  _CountingQueueMetadata() : super(title: 'Song', artist: 'Singer');

  int titleReads = 0;

  @override
  String get title {
    titleReads++;
    return super.title;
  }
}

class _ArtistCatalog extends MusicCatalogService {
  _ArtistCatalog({this.topic, this.overviewError});

  final Object? overviewError;

  final MusicArtistPage? topic;
  final searches = <String>[];
  final opened = <String>[];
  final songSearches = <String>[];

  @override
  Future<MusicCatalogSearchPage> searchVerifiedSongsPage(String query, int page,
      {bool Function()? isCurrent}) async {
    songSearches.add(query);
    return const MusicCatalogSearchPage(hits: [], rawKeys: []);
  }

  @override
  Future<List<MusicArtist>> searchArtists(String query) async {
    searches.add(query);
    return const [
      MusicArtist(name: 'Matching artist', id: 'UC0123456789012345678901'),
    ];
  }

  @override
  Future<MusicArtistPage> getArtist(String id) async {
    opened.add(id);
    if (overviewError case final error?) throw error;
    if (topic?.artist.id == id) return topic!;
    return MusicArtistPage(
        artist: MusicArtist(name: 'Featured artist', id: id),
        description: 'Channel $id',
        songs: const [MusicTrack(videoId: 'next', title: 'Artist track')]);
  }
}

class _ReleaseCatalog extends MusicCatalogService {
  final releases = <String>[];
  final Map<String, MusicCollection> collections;

  _ReleaseCatalog([this.collections = const {}]);

  @override
  Future<MusicCollection> getPlaylist(String id) async {
    releases.add(id);
    return collections[id] ??
        MusicCollection(id: id, title: 'Release listing', tracks: const [
          MusicTrack(videoId: 'bonus', title: 'Release bonus track'),
        ]);
  }
}

class _ReleasePlaybackService extends Service {
  final int? lengthSeconds;

  final Completer<void>? details;
  final requested = Completer<void>();

  _ReleasePlaybackService({this.lengthSeconds, this.details});

  @override
  Future<Video> getMusicVideo(String videoId,
      {Server? serverOverride,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) async {
    if (!requested.isCompleted) requested.complete();
    await details?.future;
    return Video(
        videoId: videoId,
        lengthSeconds: lengthSeconds,
        formatStreams: [],
        adaptiveFormats: []);
  }

  @override
  Future<List<SponsorSegment>> getSponsorSegments(
          String videoId, List<SponsorSegmentType> categories) async =>
      const [];
}

class _QueuePreparationService extends Service {
  final speculative = <String>[];
  final preparationAccounts = <String>[];
  final foreground = <String>[];
  bool openingAvailable = false;

  Video _resolvedSong(String id, Server server) => Video(
        videoId: id,
        title: id,
        playbackConnection: BackendPlayback(server),
        formatStreams: const [],
        adaptiveFormats: [
          AdaptiveFormat.fromJson({
            'url':
                '${server.url}/videoplayback?id=$id&attempt=${speculative.length}',
            'itag': '140',
            'type': 'audio/mp4',
            'clen': '3000000',
            'lmt': '1',
            'projectionType': 'RECTANGULAR',
          }),
        ],
      );

  @override
  Future<Video> getCatalogSongVideo(
      String id,
      Server server,
      VideoLoadObserver? observer,
      Future<void> Function() beforeRequest) async {
    await beforeRequest();
    return _opening(id, server);
  }

  @override
  Future<Video> getActivityVideo(String id, ActivityInstanceRoute route,
      {void Function(BackendPlayback)? onBackendRequest,
      VideoLoadObserver? loadObserver}) async {
    return _opening(id, route.primary).copyWith(
        playbackConnection:
            BackendPlayback(route.primary, activityRoute: route));
  }

  Video _opening(String id, Server server) {
    preparationAccounts.add(server.accountId);
    speculative.add(id);
    if (!openingAvailable) throw StateError('Opening request failed');
    return _resolvedSong(id, server);
  }

  @override
  Future<Video> getMusicVideo(String videoId,
      {Server? serverOverride,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) async {
    foreground.add(videoId);
    return _resolvedSong(
        videoId, serverOverride ?? await db.getCurrentlySelectedServer());
  }

  @override
  Future<List<SponsorSegment>> getSponsorSegments(
          String videoId, List<SponsorSegmentType> categories) async =>
      const [];
}

class _MusicVideoCatalog extends MusicCatalogService {
  final requests = <({
    Video song,
    bool Function() isCurrent,
    Completer<Video?> result,
  })>[];

  @override
  Future<Video?> findMusicVideo(Video song,
      {required bool Function() isCurrent}) {
    final result = Completer<Video?>();
    requests.add((song: song, isCurrent: isCurrent, result: result));
    return result.future;
  }
}

class _QueueDownloads extends DownloadManagerCubit {
  _QueueDownloads(PlayerCubit player)
      : super(const DownloadManagerState(), player);

  @override
  Future<void> onReady() async {}
}

class _UpcomingDownloads extends _QueueDownloads {
  _UpcomingDownloads(super.player);

  final requests = <({
    String id,
    bool audioOnly,
    MusicOfflinePolicy? policy,
    DownloadSourcePlan? source,
  })>[];

  @override
  Future<bool> prepareMusicDownloads() async => true;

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
    if (stillRequested?.call() == false) return false;
    requests.add((
      id: videoId,
      audioOnly: audioOnly,
      policy: musicPolicy,
      source: sourcePlan
    ));
    return true;
  }
}

class _SkippedSongCatalog extends MusicCatalogService {
  final requests = <Video>[];

  @override
  Future<MusicAlternateUploadResult> findAlternateUploads(Video original,
      {required bool Function() isCurrent}) async {
    expect(isCurrent(), isTrue);
    requests.add(original);
    return const MusicAlternateUploadResult(
        MusicAlternateUploadStatus.exhausted);
  }
}

class _PerformancesCatalog extends MusicCatalogService {
  final searches = <Completer<List<Video>>>[];
  late Video seed;
  late bool Function() current;
  late void Function(List<Video>) publish;

  @override
  Future<List<Video>> findMusicVersions(Video original,
      {required bool Function() isCurrent,
      void Function(List<Video>)? onPartialResults}) {
    seed = original;
    current = isCurrent;
    publish = onPartialResults!;
    final result = Completer<List<Video>>();
    searches.add(result);
    return result.future;
  }
}

class _Player extends TestPlayerCubit {
  bool engineOwned = false;

  @override
  bool get ownsAudioDecoder => engineOwned || super.ownsAudioDecoder;

  final preparation = ValueNotifier<Map<String, MusicPreparationStatus>>({});
  int prepareRequests = 0;
  final preparationRetries = <String>[];

  @override
  void retryMusicPreparation(String id) => preparationRetries.add(id);

  @override
  ValueListenable<Map<String, MusicPreparationStatus>>
      get musicQueuePreparationStatuses => preparation;

  @override
  void prepareUpcomingMusic() => prepareRequests++;

  int nextCalls = 0;
  final uploadChoices = ValueNotifier<List<Video>>(const []);
  final alternateReady = ValueNotifier(false);
  bool? serverPreference;
  final sourceChanges = <bool>[];
  Future<bool>? sourceChangeResult;

  @override
  bool? get preferServerForCurrentMusic => serverPreference;

  @override
  Future<bool> setPreferServerForCurrentMusic(bool preferServer) async {
    sourceChanges.add(preferServer);
    if (await sourceChangeResult == false) return false;
    serverPreference = preferServer;
    return true;
  }

  bool stagedUpload = false;
  Video? chosenUpload;
  (Video, Video, String)? chosenPerformance;
  @override
  Future<bool> playMusicPerformance(Video original, Video performance,
      {required String occurrenceId}) async {
    chosenPerformance = (original, performance, occurrenceId);
    return true;
  }

  @override
  bool get hasStagedAlternateMusicUploadChoice => stagedUpload;
  @override
  Future<void> playAlternateMusicUpload(Video choice) async {
    chosenUpload = choice;
    stagedUpload = false;
    uploadChoices.value = const [];
  }

  @override
  ValueListenable<List<Video>> get alternateMusicUploadChoices => uploadChoices;
  @override
  ValueListenable<bool> get musicAlternateUploadReady => alternateReady;
  String? unavailableOccurrence;
  @override
  bool isMusicQueueOccurrenceUnavailable(String id) =>
      id == unavailableOccurrence ||
      super.isMusicQueueOccurrenceUnavailable(id);

  bool offerBackupOnSelectionFailure = false;
  @override
  bool get canConfigureMusicSelectionBackup => offerBackupOnSelectionFailure;
  int previousCalls = 0;
  Zone? transportZone;
  Zone? seekZone;
  Zone? enqueueZone;
  Future<void>? switching;
  int playlistRetries = 0;
  final localQueueRequests = <List<LocalMusicTrack>>[];
  Future<void>? localQueueStartup;
  final offlineSelections = <List<DownloadedVideo>>[];
  final musicPlayRequests = <List<Video>>[];
  List<(Server, int)>? instanceSelections;
  Object? playlistError;
  PlaylistReference? sourcePlaylist;
  String? queueTitle;
  bool? queueComplete;
  Duration? sought;
  ValueNotifier<PlayingMusicContentAdvisory?>? reportedMusicAdvisory;
  IdedVideo? previewMusicEntry;
  (String, bool)? lastSleepRequest;
  Duration? sleepRemainingOverride;

  _Player(super.initialState, super.settings);

  @override
  Future<void> selectPlaybackInstance(Server choice,
      {required int expectedGeneration}) async {
    final selections = instanceSelections;
    if (selections == null) {
      return super.selectPlaybackInstance(choice,
          expectedGeneration: expectedGeneration);
    }
    selections.add((choice, expectedGeneration));
  }

  @override
  Duration? get sleepRemaining =>
      sleepRemainingOverride ?? super.sleepRemaining;

  @override
  ValueListenable<PlayingMusicContentAdvisory?> get musicContentAdvisory =>
      reportedMusicAdvisory ?? super.musicContentAdvisory;

  @override
  IdedVideo? get openingMusicEntry =>
      previewMusicEntry ?? super.openingMusicEntry;

  Future<void> startSongs(List<Video> songs, int index) =>
      super.playVideo(songs, audio: true, startIndex: index);

  Future<void> seed(PlayerState next) async {
    // Start session persistence outside the widget test's fake frame clock.
    await TestWidgetsFlutterBinding.instance.runAsync(() async => emit(next));
  }

  @override
  void sleep(SleepTimer sleepTimer,
      {bool finishSong = false, bool fadeOut = false}) {
    lastSleepRequest = ('timed', fadeOut);
    super.sleep(sleepTimer, finishSong: finishSong, fadeOut: fadeOut);
  }

  @override
  void sleepAtEndOfTrack({bool fadeOut = false}) {
    lastSleepRequest = ('endOfSong', fadeOut);
    super.sleepAtEndOfTrack(fadeOut: fadeOut);
  }

  @override
  void sleepAfterTracks(int tracks, {bool fadeOut = false}) {
    lastSleepRequest = ('trackCount', fadeOut);
    super.sleepAfterTracks(tracks, fadeOut: fadeOut);
  }

  @override
  void playNext({bool userInitiated = true}) {
    nextCalls++;
    transportZone?.run(() => super.playNext(userInitiated: userInitiated));
  }

  @override
  void playPrevious() {
    previousCalls++;
    transportZone?.run(() => super.playPrevious());
  }

  @override
  Future<void> switchToVideo(Video video, {Duration? startAt}) =>
      switching = super.switchToVideo(video, startAt: startAt);

  @override
  Future<void> playVideo(List<Video> videos,
      {bool? audio,
      Duration? startAt,
      bool? playing,
      int? startIndex,
      String? queueTitle,
      PlaylistReference? recommendationSource,
      bool fromMusic = false,
      bool songTap = false,
      bool collectionDetail = false}) async {
    musicPlayRequests.add(videos);
    await seed(state.copyWith(
        videos: videos,
        currentlyPlaying: videos[startIndex ?? 0],
        isHidden: false,
        isMini: false,
        isAudio: audio == true));
  }

  @override
  Future<void> playLocalMusic(List<LocalMusicTrack> tracks,
      {int startIndex = 0,
      String? queueTitle,
      bool songTap = false,
      bool collectionDetail = false}) async {
    localQueueRequests.add(List.of(tracks));
    if (localQueueStartup case final startup?) await startup;
  }

  @override
  Future<bool> enqueueOfflineMusicCopies(List<DownloadedVideo> entries,
          {required bool next}) =>
      (enqueueZone ?? Zone.current)
          .run(() => super.enqueueOfflineMusicCopies(entries, next: next));

  @override
  Future<void> playOfflineMusicSelection(List<DownloadedVideo> entries) async {
    offlineSelections.add(List.of(entries));
  }

  @override
  Future<bool> enqueueMusicSongs(List<Video> selection,
          {required bool next,
          List<DownloadedVideo>? downloads,
          PlaylistReference? recommendationSource}) =>
      (enqueueZone ?? Zone.current).run(() => super.enqueueMusicSongs(selection,
          next: next,
          downloads: downloads,
          recommendationSource: recommendationSource));

  @override
  Object? get playlistLoadingError => playlistError;

  @override
  String? get musicQueueTitle => queueTitle ?? super.musicQueueTitle;

  @override
  PlaylistReference? get playlistReference =>
      sourcePlaylist ?? super.playlistReference;

  @override
  bool get playlistComplete => queueComplete ?? super.playlistComplete;

  @override
  void retryPlaylistLoading() {
    playlistRetries++;
    playlistError = null;
    playlistLoadingRevision.value++;
  }

  @override
  void seek(Duration position) {
    sought = position;
    (seekZone ?? Zone.current).run(() => super.seek(position));
  }
}

class _PendingAudioFocus extends Fake implements AudioSession {
  final activation = Completer<bool>();

  @override
  Future<bool> setActive(bool active,
          {AVAudioSessionSetActiveOptions? avAudioSessionSetActiveOptions,
          AndroidAudioFocusGainType? androidAudioFocusGainType,
          AndroidAudioAttributes? androidAudioAttributes,
          bool? androidWillPauseWhenDucked,
          AudioSessionConfiguration fallbackConfiguration =
              const AudioSessionConfiguration.music()}) =>
      active ? activation.future : Future.value(true);
}

class _MountedWaveformAudio extends Fake implements AudioPlayerCubit {
  @override
  MountedMusicWaveform? mountedMusicWaveform;

  @override
  final stream = const Stream<AudioPlayerState>.empty();

  @override
  void cancelMusicSelection() {}
}

class _Settings extends TestSettingsCubit {
  _Settings(super.initialState, super.appCubit);

  @override
  Future<void> saveSetting(SettingsValue value) async {
    emit(state.copyWith(settings: {...state.settings, value.name: value}));
  }
}

class _App extends TestAppCubit {
  _App(super.initialState);

  void profileChanged(String id) => emit(state.copyWith(profileId: id));
}

// A captioned track must never substitute speech recognition for missing lyrics.
class _CaptionService extends Service {
  int requests = 0;

  @override
  Future<String> getPlaybackCaptions(String videoId, Caption caption,
      {required Server server}) async {
    requests++;
    throw StateError('Unexpected caption lookup');
  }

  @override
  Future<VideoTranscript> getTranscript(String videoId, Caption caption,
      {Server? serverOverride, bool Function()? isCurrent}) async {
    requests++;
    throw StateError('Unexpected transcript lookup');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _App app;
  late TestSettingsCubit settings;
  late _Player player;
  const song = Video(
      videoId: 'song',
      title: 'Song',
      author: 'Singer',
      lengthSeconds: 180,
      musicMetadata:
          MusicMetadata(title: 'Song', artist: 'Singer', album: 'Album'));
  const next = Video(
      videoId: 'next',
      title: 'Next',
      lengthSeconds: 180,
      musicMetadata: MusicMetadata(title: 'Next', artist: 'Singer'));

  setUp(() async {
    app_main.darkColorScheme = ColorScheme.fromSeed(
        seedColor: Colors.blue, brightness: Brightness.dark);
    db = await createPlayerTestDatabase();
    usePlayableMusicFixtures(db);
    app = _App(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = _Settings(SettingsState.init(), app);
    player = _Player(
        PlayerState.init([song, next]).copyWith(
            currentlyPlaying: song,
            playQueue: ListQueue.of([next.videoId]),
            isAudio: true,
            isMini: false,
            isHidden: false,
            top: 0,
            position: const Duration(seconds: 30),
            mediaEvent: const MediaEvent(state: MediaState.ready)),
        settings);
  });

  tearDown(() async {
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
  });

  Future<void> pump(WidgetTester tester,
      {Size size = const Size(390, 844),
      double scale = 1,
      bool disableAnimations = false,
      String? fontFamily,
      PlayerCubit? queuePlayer,
      Widget child = const MusicPlayer()}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<AppCubit>.value(value: app),
          BlocProvider<SettingsCubit>.value(value: settings),
          BlocProvider<PlayerCubit>.value(value: queuePlayer ?? player),
        ],
        child: MaterialApp(
          theme: fontFamily == null ? null : ThemeData(fontFamily: fontFamily),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(scale),
                  disableAnimations: disableAnimations),
              child: child!),
          home: Scaffold(body: child),
        )));
    await tester.pump();
  }

  for (final mini in [false, true]) {
    testWidgets('Music progress updates only the timeline (mini: $mini)',
        (tester) async {
      final queue = CountingVideoQueue([
        song,
        next,
        for (var i = 0; i < 600; i++) next.copyWith(videoId: 'extra-$i'),
      ]);
      Future<void> progress(int seconds) => player.seed(player.state.copyWith(
            position: Duration(seconds: seconds),
            mediaEvent: MediaEvent(
                state: MediaState.playing,
                type: MediaEventType.progress,
                value: Duration(seconds: seconds)),
          ));
      await player.seed(
          player.state.copyWith(isMini: mini, isPlaying: true, videos: queue));
      await progress(30);
      await pump(tester,
          child: mini ? const MusicMiniPlayer() : const MusicPlayer());
      await tester.pumpAndSettle();
      final title = mini
          ? find.text('Song')
          : find.byKey(const ValueKey('music-player-title'));
      final controls = [
        title,
        if (!mini) ...[
          find.byKey(const ValueKey('music-player-shuffle')),
          find
              .descendant(
                  of: find.byKey(const ValueKey('music-instance-quick')),
                  matching: find.byType(Shortcuts))
              .first,
        ],
      ];
      final originals = [
        for (final control in controls) tester.widget(control)
      ];
      queue.visits = 0;
      for (var second = 31; second <= 36; second++) {
        await progress(second);
        await tester.pump();
        for (final (index, control) in controls.indexed) {
          expect(tester.widget(control), same(originals[index]),
              reason: control.toString());
        }
        if (mini) {
          expect(
              tester
                  .widget<LinearProgressIndicator>(
                      find.byKey(const ValueKey('music-mini-progress')))
                  .value,
              closeTo(second / 180, 1e-6));
        } else {
          expect(
              tester
                  .widget<MusicPlayerScrubber>(find.byType(MusicPlayerScrubber))
                  .position,
              second * 1000);
        }
      }
      expect(queue.visits, 0);
      await player.seed(player.state.copyWith(currentlyPlaying: next));
      await tester.pump();
      expect(find.text('Next'), findsWidgets);
      expect(find.text('Song'), findsNothing);
    });
  }

  testWidgets('the first engine-owned song defers controls until source load',
      (tester) async {
    player.engineOwned = true;
    player.musicSelectionFeedback.value = MusicSelectionStatus(
        player.musicQueueSelectionOccurrence(song),
        showOpeningPlayer: true,
        deferPlayerSurface: true);
    await pump(tester, child: const Stack(children: [Player(844)]));
    expect(find.byType(MusicPlayerOpening), findsOneWidget);
    expect(find.byType(MusicPlayer, skipOffstage: false), findsNothing);
    player.musicSelectionFeedback.value = MusicSelectionStatus(
        player.musicQueueSelectionOccurrence(song),
        showOpeningPlayer: true);
    await tester.pump();
    expect(find.byType(MusicPlayerOpening), findsOneWidget);
    expect(find.byType(MusicPlayer, skipOffstage: false), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });

  MusicSelectionStatus failedMediaHost() =>
      MusicSelectionStatus(player.musicQueueSelectionOccurrence(next),
          failed: true,
          failure: const RecordingPlaybackFailure(
              error: PlaybackFailureReason.separateMediaHost,
              instance: null,
              stage: RecordingFailureStage.audio,
              reason: PlaybackFailureReason.separateMediaHost));

  testWidgets('mini selection recovery stays inside a short viewport',
      (tester) async {
    await player
        .seed(player.state.copyWith(currentlyPlaying: null, isMini: true));
    await pump(tester,
        size: const Size(568, 230),
        scale: 2,
        child: const Stack(children: [Text('Browse'), Player(230)]));
    player.musicSelectionFeedback.value = failedMediaHost();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final reason = find.text(
        AppLocalizations.of(tester.element(find.byType(Player)))!
            .playbackSeparateMediaHost);
    expect(tester.getTopLeft(reason).dy, isNonNegative);
    final details = find.text('Details');
    await tester.ensureVisible(details);
    await tester.pumpAndSettle();
    expect(details.hitTestable(), findsOneWidget);
    player.musicSelectionFeedback.value = null;
    await tester.pumpAndSettle();
    expect(find.text('Browse').hitTestable(), findsOneWidget);
  });

  testWidgets('a failed selection leaves landscape transport reachable',
      (tester) async {
    await pump(tester, size: const Size(568, 230), scale: 2);
    final play = find.byKey(const ValueKey('music-player-play'));
    final original = tester.getRect(play);
    player.musicSelectionFeedback.value = failedMediaHost();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(play.hitTestable(), findsOneWidget);
    final details = find.text('Details');
    await tester.ensureVisible(details);
    await tester.pumpAndSettle();
    expect(details.hitTestable(), findsOneWidget);
    await tester.tap(play);
    expect(player.state.mediaCommand?.type, MediaCommandType.play);
    expect(player.state.currentlyPlaying, song);
    player.musicSelectionFeedback.value = null;
    await tester.pumpAndSettle();
    expect(tester.getRect(play), original);
  });

  testWidgets('full player shows the selected occurrence and keeps transport',
      (tester) async {
    final occurrence = player.musicQueueSelectionOccurrence(next);
    await pump(tester);
    final locals =
        AppLocalizations.of(tester.element(find.byType(MusicPlayer)))!;
    player.musicSelectionFeedback.value = MusicSelectionStatus(occurrence);
    await tester.pump();
    final ring = find.byKey(const ValueKey('music-player-loading-ring'));
    expect(ring, findsOneWidget);
    expect(find.bySemanticsLabel(locals.musicSelectionLoading('Next')),
        findsOneWidget);
    expect(find.text(locals.musicSelectionLoading('Next')), findsNothing);
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('music-player-title')))
            .data,
        'Song');
    final play = find.byKey(const ValueKey('music-player-play'));
    await tester.ensureVisible(play);
    await tester.tap(play);
    expect(player.state.mediaCommand?.type, MediaCommandType.play);
    expect(player.state.currentlyPlaying, song);
    player.musicSelectionFeedback.value =
        MusicSelectionStatus(occurrence, failed: true);
    await tester.pump();
    expect(ring, findsNothing);
    expect(find.byTooltip(locals.retry), findsOneWidget);
    expect(find.text(locals.musicSelectionFailed('Next')), findsOneWidget);
  });

  for (final standbyReady in [true, false]) {
    testWidgets(
        'automatic Music handoff presents loading only for a cold source (ready: $standbyReady)',
        (tester) async {
      final previousService = service;
      service = _ReleasePlaybackService(lengthSeconds: 180);
      final current = song.copyWith(formatStreams: [], adaptiveFormats: []);
      final successor = next.copyWith(formatStreams: [], adaptiveFormats: []);
      final successorId = playbackQueueId(successor);
      final focus = _PendingAudioFocus();
      final queue = TestPlayerCubit(
          PlayerState.init([current, successor]).copyWith(
            currentlyPlaying: current,
            playQueue: ListQueue.of([successorId]),
            isAudio: true,
            isPlaying: true,
            isMini: false,
            isHidden: false,
            mediaEvent: const MediaEvent(state: MediaState.ready),
          ),
          settings)
        ..audioSession = focus
        ..isMusicStandbyBuffered =
            (entry) => standbyReady && playbackQueueId(entry) == successorId;
      app_main.mediaHandler = MediaHandler(queue);
      final ring = find.byKey(const ValueKey('music-player-loading-ring'));
      final miniProgress = find.byKey(const ValueKey('music-mini-progress'));
      void expectLoading(bool loading) {
        expect(ring, loading ? findsOneWidget : findsNothing);
        expect(tester.widget<LinearProgressIndicator>(miniProgress).value,
            loading ? isNull : isNotNull);
      }

      try {
        await tester.runAsync(() => db.upsertServer(
            const Server(url: 'https://instance.example', inUse: true)));
        await pump(tester,
            queuePlayer: queue,
            child: const Column(children: [
              Expanded(child: MusicPlayer()),
              MusicMiniPlayer(),
            ]));
        expectLoading(false);

        await tester.runAsync(() async {
          queue.setEvent(const MediaEvent(state: MediaState.completed));
          await Future<void>.delayed(Duration.zero);
        });
        await tester.pump();
        expect(queue.state.currentQueueId, playbackQueueId(current));
        expect(queue.openingMusicEntry?.videoId, successor.videoId);
        expectLoading(!standbyReady);

        await tester.runAsync(() async {
          final committed = queue.stream
              .firstWhere((state) => state.currentQueueId == successorId)
              .timeout(const Duration(seconds: 3));
          focus.activation.complete(true);
          await committed;
        });
        await tester.pump();
        expect(queue.playbackStatus,
            standbyReady ? MediaState.ready : MediaState.loading);
        expectLoading(!standbyReady);

        if (standbyReady) {
          queue.setEvent(const MediaEvent(state: MediaState.buffering));
          await tester.pump();
          expectLoading(true);
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() async {
          if (!focus.activation.isCompleted) focus.activation.complete(false);
          await queue.close();
        });
        service = previousService;
      }
    });
  }

  void mockWaveform(Future<Object?> Function(MethodCall) handler) {
    const channel =
        MethodChannel('com.github.dvbeckwitt.videre/music_waveform');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, handler);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  testWidgets('Wave follows the mounted song and retires old seeks and peaks',
      (tester) async {
    final extracts = <String, Completer<List<double>>>{};
    final cancelled = <int>{};
    final requests = <String, int>{};
    mockWaveform((call) async {
      final args = call.arguments as Map;
      final id = args['requestId'] as int;
      if (call.method == 'cancel') {
        cancelled.add(id);
        return null;
      }
      final uri = args['uri'] as String;
      if (call.method == 'revision') return 'fixture';
      expect(call.method, 'extract');
      requests[uri] = id;
      return (extracts[uri] = Completer<List<double>>()).future;
    });

    MountedMusicWaveform fixture(String name, int revision) => (
          source: (
            uri: Uri.parse('file:///downloads/waveform-test-$name.wav'),
            startUs: null,
            endUs: null
          ),
          revision: revision,
          duration: const Duration(milliseconds: 180750),
        );

    final first = fixture('first', 1);
    final second = fixture('second', 2);
    final third = fixture('third', 3);
    final audio = _MountedWaveformAudio()..mountedMusicWaveform = first;
    player.manualMusicPreparer = audio;
    await tester.runAsync(() => MusicScrubberStyle.wave.save(db));
    await pump(tester);
    final scrubber = find.byType(MusicPlayerScrubber);
    List<double>? displayedPeaks() =>
        tester.widget<MusicPlayerScrubber>(scrubber).waveformPeaks;
    expect(displayedPeaks(), isNull);
    final firstUri = first.source.uri.toString();
    expect(extracts, contains(firstUri));

    final drag = await tester.startGesture(tester.getCenter(scrubber));
    await drag.moveBy(const Offset(50, 0));
    audio.mountedMusicWaveform = second;
    await player.seed(player.state.copyWith(currentlyPlaying: next));
    await drag.up();
    await tester.pumpAndSettle();
    expect(player.sought, isNull);
    expect(cancelled, contains(requests[firstUri]));

    final secondPeaks = List.generate(256, (i) => i < 128 ? 0.8 : 0.1);
    extracts[second.source.uri.toString()]!.complete(secondPeaks);
    await tester.pumpAndSettle();
    expect(displayedPeaks(), secondPeaks);

    player.seek(second.duration!);
    expect(player.state.position, second.duration);
    extracts[firstUri]!.complete(List.filled(256, 0.5));
    await tester.pumpAndSettle();
    expect(displayedPeaks(), secondPeaks);

    await player
        .seed(player.state.copyWith(position: const Duration(seconds: 31)));
    await tester.pumpAndSettle();
    expect(displayedPeaks(), secondPeaks);
    final replacement = fixture('replacement', 1);
    final decoder = _MountedWaveformAudio()..mountedMusicWaveform = replacement;
    player.manualMusicPreparer = decoder;
    await player
        .seed(player.state.copyWith(position: const Duration(seconds: 32)));
    await tester.pumpAndSettle();
    expect(displayedPeaks(), isNull);
    final newPeaks = List.filled(256, 0.25);
    expect(extracts, contains(replacement.source.uri.toString()));
    extracts[replacement.source.uri.toString()]!.complete(newPeaks);
    await tester.pumpAndSettle();
    expect(displayedPeaks(), newPeaks);

    decoder.mountedMusicWaveform = third;
    await player.seed(player.state.copyWith(currentlyPlaying: song));
    await tester.pumpAndSettle();
    expect(displayedPeaks(), isNull);
    final thirdUri = third.source.uri.toString();
    await tester.runAsync(() => MusicScrubberStyle.continuous.save(db));
    await tester.pumpAndSettle();
    expect(cancelled, contains(requests[thirdUri]));
    extracts[thirdUri]!.complete(List.filled(256, 0.5));
    await tester.pumpAndSettle();
    expect(displayedPeaks(), isNull);
    expect(extracts, hasLength(4));
  });

  testWidgets('Music players start with Classic purple and update live',
      (tester) async {
    await pump(tester);
    final playButton = find.byKey(const ValueKey('music-player-play'));
    expect(Theme.of(tester.element(playButton)).colorScheme,
        ThemePalette.classicDark);

    await tester.runAsync(() => settings.setThemePalette(ThemePalette.neutral));
    await tester.pump();
    expect(Theme.of(tester.element(playButton)).colorScheme.surface,
        const Color(0xff121212));
    await tester
        .runAsync(() => settings.setThemePalette(ThemePalette.classicPurple));
    await tester.pump();
    expect(Theme.of(tester.element(playButton)).colorScheme,
        ThemePalette.classicDark);
    final style = tester.widget<IconButton>(playButton).style!;
    final fill = style.backgroundColor!.resolve({})!;
    final ink = style.foregroundColor!.resolve({})!;
    expect(fill, ThemePalette.classicDark.primaryContainer);
    expect(ink, ThemePalette.classicDark.onPrimaryContainer);
    expect((ink.computeLuminance() + 0.05) / (fill.computeLuminance() + 0.05),
        greaterThanOrEqualTo(4.5));
    await pump(tester, child: const MusicMiniPlayer());
    final progress = tester.widget<LinearProgressIndicator>(
        find.byKey(const ValueKey('music-mini-progress')));
    expect(progress.color, ThemePalette.classicDark.onPrimaryContainer);
  });

  testWidgets('Gruvbox Music players follow the effective app brightness',
      (tester) async {
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(dispatcher.clearPlatformBrightnessTestValue);
    await tester.runAsync(() => settings.setThemePalette(ThemePalette.gruvbox));

    final play = find.byKey(const ValueKey('music-player-play'));
    final progress = find.byKey(const ValueKey('music-mini-progress'));
    const players = Column(children: [
      Expanded(child: MusicPlayer()),
      MusicMiniPlayer(),
    ]);
    await pump(tester, child: players);

    void expectColors(ColorScheme colors) {
      expect(Theme.of(tester.element(play)).colorScheme, colors);
      final style = tester.widget<IconButton>(play).style!;
      expect(style.backgroundColor!.resolve({}), colors.primaryContainer);
      expect(style.foregroundColor!.resolve({}), colors.onPrimaryContainer);
      expect(tester.widget<LinearProgressIndicator>(progress).color,
          colors.onPrimaryContainer);
    }

    final light = ThemePalette.gruvbox.seededScheme(Brightness.light);
    final dark = ThemePalette.gruvbox.seededScheme(Brightness.dark);
    expectColors(light);

    dispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pump();
    expectColors(dark);

    await tester.runAsync(() => settings.setThemeMode(ThemeMode.light));
    await tester.pump();
    expectColors(light);

    dispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.runAsync(() async {
      await settings.setThemeMode(ThemeMode.dark);
      await settings.toggleBlackBackground(true);
    });
    await tester.pump();
    expectColors(dark.copyWith(surface: Colors.black));
    expect(tester.takeException(), isNull);
  });

  testWidgets('opening a song uses the same saved appearance as Now Playing',
      (tester) async {
    await tester.runAsync(() => MusicPlayerBackground.gradient.save(db));
    await pump(tester,
        disableAnimations: true,
        child: const MusicPlayerOpening.loading(entry: next));

    final ring = find.byKey(const ValueKey('music-player-loading-ring'));
    final cover = find.byKey(const ValueKey('music-player-opening-artwork'));
    final backdrop =
        find.byKey(const ValueKey('music-player-artwork-background'));
    expect(
        Theme.of(tester.element(ring)).colorScheme, ThemePalette.classicDark);
    final indicator = tester.widget<CircularProgressIndicator>(ring);
    expect(indicator.color, ThemePalette.classicDark.onPrimaryContainer);
    expect(indicator.value, isNotNull,
        reason: 'Reduced motion keeps a visible, stationary loading ring.');
    final locals = AppLocalizations.of(tester.element(ring))!;
    expect(find.bySemanticsLabel(locals.musicSelectionLoading('Next')),
        findsOneWidget);
    expect(
        tester.widget<ClipRRect>(cover).borderRadius, isNot(BorderRadius.zero));
    expect(tester.widget<MusicPlayerBackgroundView>(backdrop).style,
        MusicPlayerBackground.gradient);
    final backdropArt = find.descendant(
        of: backdrop, matching: find.byType(MusicPlaybackArtwork));
    expect(tester.widget<MusicPlaybackArtwork>(backdropArt).video, same(next));
    expect(find.byKey(const ValueKey('music-player-play')), findsNothing);

    await tester.runAsync(() async {
      await settings.setThemePalette(ThemePalette.neutral);
      await MusicPlayerBackground.solid.save(db);
      await MusicCoverCorners.square.save(db);
    });
    await tester.pump();
    final openingColors = Theme.of(tester.element(ring)).colorScheme;
    expect(openingColors.surface, const Color(0xff121212));
    expect(backdrop, findsNothing);
    expect(tester.widget<ClipRRect>(cover).borderRadius, BorderRadius.zero);

    await player.seed(player.state.copyWith(currentlyPlaying: next));
    player.setEvent(const MediaEvent(state: MediaState.buffering));
    await pump(tester);
    final play = find.byKey(const ValueKey('music-player-play'));
    expect(Theme.of(tester.element(play)).colorScheme, openingColors);
    expect(
        tester
            .widget<MusicPlayerArtwork>(find.byType(MusicPlayerArtwork))
            .video,
        same(next));
    expect(backdrop, findsNothing);
    expect(tester.widget<CircularProgressIndicator>(ring).value, isNull);
    expect(tester.getCenter(ring), tester.getCenter(play));
    player.setEvent(const MediaEvent(state: MediaState.ready));
    await tester.pump();
    await tester.pump();
    expect(ring, findsNothing);
  });

  testWidgets(
      'the song player distinguishes a blocked media host from other failures',
      (tester) async {
    await pump(tester);
    final locals =
        AppLocalizations.of(tester.element(find.byType(MusicPlayer)))!;
    player.setEvent(const MediaEvent(
        state: MediaState.error,
        value: PlaybackFailureReason.separateMediaHost));
    await tester.pump();
    await tester.pump();
    expect(find.text(locals.playbackSeparateMediaHost), findsOneWidget);
    expect(find.text(locals.retry), findsOneWidget);
    expect(find.text(locals.playbackBackupInstance), findsNothing);
    player.setEvent(const MediaEvent(state: MediaState.error));
    await tester.pump();
    await tester.pump();
    expect(find.text(locals.playbackSeparateMediaHost), findsNothing);
    expect(find.text(locals.musicPlaybackError), findsOneWidget);
    expect(find.text(locals.playbackBackupInstance), findsNothing);
  });

  for (final compact in [false, true]) {
    testWidgets(
        'failed Music selection opens Instances without replay (compact=$compact)',
        (tester) async {
      const primary = Server(id: 'primary', url: 'https://primary.example');
      await tester.runAsync(() async {
        await db.upsertServer(primary);
        await db.useServer(primary);
      });
      await pump(tester, child: MusicSelectionNotice(compact: compact));
      final occurrence = player.musicQueueSelectionOccurrence(next);
      var attempts = 0;
      await player.selectMusicOccurrence(occurrence, (_) async {
        attempts++;
        throw StateError('No failure evidence');
      });
      final failure = player.musicSelectionFeedback.value!;
      expect(failure.failed, isTrue);
      expect(failure.failure, isNull);
      final mounted = player.state.currentlyPlaying;
      final queue = player.state.playQueue.toList();
      await tester.pump();

      expect(find.text('Could not play Next.'), findsOneWidget);
      final action =
          compact ? find.byTooltip('Instances') : find.text('Instances');
      expect(action, findsOneWidget);
      await tester.tap(action);
      await tester.pumpAndSettle();

      final page = tester.widget<InstancesScreen>(find.byType(InstancesScreen));
      expect(page.activity, InstanceActivity.music);
      expect(attempts, 1);
      expect(player.state.currentlyPlaying, same(mounted));
      expect(player.state.playQueue, queue);
      expect(player.musicSelectionFeedback.value, same(failure));
      expect((await tester.runAsync(db.getCurrentlySelectedServer))!.accountId,
          primary.accountId);
      expect(
          InstanceActivityPreferences.isConfigured(db, InstanceActivity.music),
          isFalse);
    });
  }

  testWidgets(
      'online Music decoder failure without a picker can open Instances',
      (tester) async {
    await pump(tester);
    expect(player.canChangePlaybackInstance, isFalse);
    final failure = RecordingPlaybackFailure(
        error: StateError('Audio open failed'),
        instance: null,
        stage: RecordingFailureStage.audio);
    player.setEvent(MediaEvent(state: MediaState.error, value: failure));
    await tester.pumpAndSettle();
    expect(find.text('Details'), findsOneWidget);
    expect(find.text('Choose instance'), findsNothing);
    final action = find.text('Instances');
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(
        tester.widget<InstancesScreen>(find.byType(InstancesScreen)).activity,
        InstanceActivity.music);
    expect(player.state.currentlyPlaying, song);
    expect(player.recordingPlaybackFailure, same(failure));
  });

  testWidgets('local Music selection failures omit Instances', (tester) async {
    await pump(tester, child: const MusicSelectionNotice(compact: true));
    final downloaded = next.copyWith(downloadPlaybackOnly: true);
    final occurrence = player.musicQueueSelectionOccurrence(downloaded);
    await player.selectMusicOccurrence(
        occurrence, (_) async => throw StateError('Local file unavailable'));
    await tester.pump();
    expect(find.text('Could not play Next.'), findsOneWidget);
    expect(find.byTooltip('Retry'), findsOneWidget);
    expect(find.byTooltip('Instances'), findsNothing);
    expect(find.text('Instances'), findsNothing);
  });

  Future<void> openBackupEditor(WidgetTester tester) async {
    final action = find.text('Playback backup instance');
    await tester.ensureVisible(action);
    await tester.tap(action);
    final firstChoice = find.text('First choice');
    for (var i = 0; i < 15 && firstChoice.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(firstChoice, findsOneWidget);
    expect(find.widgetWithText(AppBar, 'Music'), findsOneWidget);
  }

  testWidgets('online playback failures open and save the Music backup order',
      (tester) async {
    const primary = Server(id: 'primary', url: 'https://primary.example');
    const backup = Server(id: 'backup', url: 'https://backup.example');
    await tester.runAsync(() async {
      await db.upsertServer(primary);
      await db.upsertServer(backup);
      await db.useServer(primary);
    });
    await pump(tester);
    player.setEvent(const MediaEvent(
        state: MediaState.error,
        value: PlaybackFailureReason.temporaryStreamFailure));
    await tester.pumpAndSettle();
    await openBackupEditor(tester);
    final add = find.text('Add backup');
    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    final choice = find.text(backup.url);
    expect(find.text('Best saved instance'), findsOneWidget);
    await tester.tap(choice);
    await tester.pumpAndSettle();
    final save = find.text('Save');
    await tester.ensureVisible(save);
    await tester.tap(save);
    List<String> backups(InstanceActivity activity) =>
        InstanceActivityPreferences.preference(db, activity).backups;
    for (var i = 0; i < 15 && backups(InstanceActivity.music).isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(backups(InstanceActivity.music),
        [InstanceActivityPreferences.choiceId(backup)]);
    expect(backups(InstanceActivity.video), isEmpty);
    expect((await tester.runAsync(db.getCurrentlySelectedServer))!.accountId,
        primary.accountId);

    await player.seed(player.state
        .copyWith(currentlyPlaying: song.copyWith(downloadPlaybackOnly: true)));
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Playback backup instance'), findsNothing);
  });

  testWidgets('Music offers the checked uploads and retires a stale picker',
      (tester) async {
    const offer = Video(
        videoId: 'otherupload',
        title: 'Song (Audio)',
        author: 'Singer - Topic',
        lengthSeconds: 182);
    await pump(tester);
    player.setEvent(const MediaEvent(
        state: MediaState.error,
        value: PlaybackFailureReason.chooseMusicUpload));
    player.uploadChoices.value = const [offer];
    await tester.pumpAndSettle();
    final choose = find.text('Choose another version');
    await tester.ensureVisible(choose);
    await tester.tap(choose);
    await tester.pumpAndSettle();
    expect(find.text('Song (Audio)'), findsOneWidget);
    expect(find.text('Singer - Topic · 03:02'), findsOneWidget);
    expect(player.state.currentlyPlaying, same(song));
    player.uploadChoices.value = const [];
    await tester.pumpAndSettle();
    expect(find.text('Song (Audio)'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(choose, findsNothing);
    expect(player.state.currentlyPlaying, same(song));
  });

  testWidgets('Now Playing and mini credit the version that is playing',
      (tester) async {
    const upload = Video(
        videoId: 'cover',
        title: 'Song (Acoustic Cover)',
        author: 'Cover Artist');
    final playing = const MusicAlternateUpload(upload, sameRecording: false)
        .playbackFor(song);
    await player.seed(player.state.copyWith(currentlyPlaying: playing));
    player.alternateReady.value = true;
    await pump(tester);
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('music-player-title')))
            .data,
        'Song (Acoustic Cover)');
    expect(find.text('Cover Artist'), findsOneWidget);
    await pump(tester, child: const MusicMiniPlayer());
    expect(find.text('Song (Acoustic Cover)'), findsOneWidget);
    expect(find.text('Cover Artist'), findsOneWidget);
    expect(player.state.videos.first, song);
    expect(player.state.currentlyPlaying?.videoId, song.videoId);
  });

  const originalPerformance = Video(
      videoId: 'original001',
      queueEntryId: 'occurrence-7',
      title: 'Hallelujah',
      lengthSeconds: 225,
      isListed: true,
      musicMetadata:
          MusicMetadata(title: 'Hallelujah', artist: 'Leonard Cohen'));
  const coverPerformance = Video(
      videoId: 'singercover',
      title: 'Hallelujah',
      lengthSeconds: 412,
      isListed: true,
      musicMetadata:
          MusicMetadata(title: 'Hallelujah', artist: 'Jeff Buckley'));

  Future<_PerformancesCatalog> openPerformances(WidgetTester tester,
      {bool television = false, Video? playing}) async {
    final previous = musicCatalogService;
    final catalog = _PerformancesCatalog();
    musicCatalogService = catalog;
    addTearDown(() => musicCatalogService = previous);
    await player.seed(player.state.copyWith(
        videos: [originalPerformance, next],
        currentlyPlaying: playing ?? originalPerformance));
    await pump(tester,
        size: television ? const Size(1200, 720) : const Size(410, 830),
        child: MusicPlayer(television: television));
    expect(catalog.searches, isEmpty);
    final button = find.byKey(const ValueKey('music-player-versions'));
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(catalog.searches, hasLength(1));
    expect(catalog.current(), isTrue);
    return catalog;
  }

  testWidgets(
      'Other versions shows a new performer immediately and selects their exact recording',
      (tester) async {
    final catalog = await openPerformances(tester);
    expect(find.text('Finding music…'), findsOneWidget);
    catalog.publish([coverPerformance]);
    await tester.pumpAndSettle();
    expect(find.textContaining('Jeff Buckley'), findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey('music-performance-singercover')));
    await tester.pumpAndSettle();
    expect(player.chosenPerformance,
        (originalPerformance, coverPerformance, 'occurrence-7'));
    expect(catalog.current(), isFalse);
    catalog.searches.single.complete([coverPerformance]);
  });

  testWidgets(
      'TV version search retries errors and ignores late choices after the song changes',
      (tester) async {
    final catalog = await openPerformances(tester, television: true);
    catalog.searches.single.completeError(Exception('Offline'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SimpleDialogOption, 'Retry'));
    await tester.pumpAndSettle();
    expect(catalog.searches, hasLength(2));
    await player.seed(player.state.copyWith(currentlyPlaying: next));
    catalog.publish([coverPerformance]);
    catalog.searches.last.complete([coverPerformance]);
    await tester.pumpAndSettle();
    expect(find.textContaining('Jeff Buckley'), findsNothing);
    expect(find.text('This source is no longer available.'), findsOneWidget);
    expect(player.chosenPerformance, isNull);
  });

  testWidgets('version picker reports an empty successful search',
      (tester) async {
    final catalog = await openPerformances(tester);
    catalog.searches.single.complete([]);
    await tester.pumpAndSettle();
    expect(find.text('No matching version was found.'), findsOneWidget);
    expect(find.text('Finding music…'), findsNothing);
  });

  testWidgets('Other versions is hidden for private, bound and unknown songs',
      (tester) async {
    final catalog = await openPerformances(tester);
    final server = (await tester.runAsync(() async {
      await db.upsertServer(
          const Server(url: 'https://instance.example', inUse: true));
      return db.getCurrentlySelectedServer();
    }))!;
    for (final unavailable in [
      originalPerformance.copyWith(isListed: false),
      originalPerformance.copyWith(title: Video.privatePlaceholderTitle),
      originalPerformance.copyWith(
          watchSource: WatchVideoAccount.fromServer(server)),
      originalPerformance.copyWith(
          isListed: null, playbackConnection: BackendPlayback(server)),
    ]) {
      await player.seed(player.state.copyWith(currentlyPlaying: unavailable));
      await tester.pumpAndSettle();
      expect(catalog.current(), isFalse);
      expect(find.text('This source is no longer available.'), findsOneWidget);
    }
    catalog.searches.single.complete([coverPerformance]);
    await tester.pumpAndSettle();
    expect(find.textContaining('Jeff Buckley'), findsNothing);
    await tester.tap(find.widgetWithText(SimpleDialogOption, 'Cancel'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-player-versions')), findsNothing);
  });

  testWidgets(
      'Other versions stays available after recovery to an upload without music credits',
      (tester) async {
    const upload = Video(
        videoId: 'backupraw01',
        title: 'Hallelujah (live)',
        author: 'A cover performer');
    final playing = const MusicAlternateUpload(upload, sameRecording: false)
        .playbackFor(originalPerformance);
    final catalog = await openPerformances(tester, playing: playing);
    expect(catalog.seed, same(playing));
    expect(catalog.seed.musicMetadata?.artist, 'Leonard Cohen');
    expect(musicTimelineId(catalog.seed), upload.videoId);
    catalog.publish([coverPerformance]);
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('music-performance-singercover')));
    await tester.pumpAndSettle();
    expect(
        player.chosenPerformance, (playing, coverPerformance, 'occurrence-7'));
    catalog.searches.single.complete([coverPerformance]);
  });

  final sourceSwitch = find.byKey(const ValueKey('music-player-source-switch'));

  testWidgets('Music source switch follows a local match on the same song',
      (tester) async {
    await pump(tester);
    expect(sourceSwitch, findsNothing);
    player.serverPreference = false;
    await player
        .seed(player.state.copyWith(position: const Duration(seconds: 31)));
    await tester.pumpAndSettle();
    expect(find.text('Play from server').hitTestable(), findsOneWidget);
    await tester.tap(sourceSwitch);
    await tester.pumpAndSettle();
    expect(player.sourceChanges, [true]);
    expect(find.text('Server preferred'), findsOneWidget);
    expect(find.text('Use local copy').hitTestable(), findsOneWidget);
    await tester.tap(sourceSwitch);
    await tester.pumpAndSettle();
    expect(player.sourceChanges, [true, false]);
    expect(find.text('Play from server'), findsOneWidget);
    player.serverPreference = null;
    await player
        .seed(player.state.copyWith(position: const Duration(seconds: 32)));
    await tester.pumpAndSettle();
    expect(sourceSwitch, findsNothing);
  });

  testWidgets('Music source switch waits for a result and allows retry',
      (tester) async {
    final result = Completer<bool>();
    player.serverPreference = false;
    player.sourceChangeResult = result.future;
    await pump(tester);
    await tester.tap(sourceSwitch);
    await tester.pump();
    expect(tester.widget<TextButton>(sourceSwitch).onPressed, isNull);
    result.complete(false);
    await tester.pumpAndSettle();
    final failure = find.text('Could not switch playback sources. Try again.');
    expect(failure, findsOneWidget);
    player.sourceChangeResult = null;
    await tester.tap(sourceSwitch);
    await tester.pumpAndSettle();
    expect(player.sourceChanges, [true, true]);
    expect(failure, findsNothing);
    expect(find.text('Use local copy'), findsOneWidget);
  });

  testWidgets('Music source switch ignores a previous profile or song',
      (tester) async {
    player.serverPreference = false;
    await pump(tester);
    final first = tester.widget<TextButton>(sourceSwitch).onPressed!;
    await player.seed(player.state.copyWith(currentlyPlaying: next));
    first();
    await tester.pumpAndSettle();
    final second = tester.widget<TextButton>(sourceSwitch).onPressed!;
    app.profileChanged('other');
    second();
    await tester.pumpAndSettle();
    expect(player.sourceChanges, isEmpty);
    expect(sourceSwitch, findsNothing);
  });

  testWidgets('Music source switch can restore local playback with TV Select',
      (tester) async {
    player.serverPreference = true;
    await pump(tester,
        size: const Size(960, 640), child: const MusicPlayer(television: true));
    final focus = Focus.of(tester.element(find.text('Use local copy')));
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(player.sourceChanges, [false]);
    expect(find.text('Play from server'), findsOneWidget);
  });

  testWidgets('alternate upload readiness is shown in both Music players',
      (tester) async {
    await pump(tester);
    final notice = find.text('Playing another upload');
    expect(notice, findsNothing);
    player.alternateReady.value = true;
    await tester.pump();
    expect(notice, findsOneWidget);
    await pump(tester, child: const MusicMiniPlayer());
    expect(notice, findsOneWidget);
    const requested =
        MusicSelectionOccurrence(source: 'search', id: 'next', title: 'Next');
    player.musicSelectionFeedback.value = const MusicSelectionStatus(requested);
    await tester.pump();
    final locals =
        AppLocalizations.of(tester.element(find.byType(MusicMiniPlayer)))!;
    expect(find.text(locals.musicSelectionLoading('Next')), findsOneWidget);
    expect(notice, findsNothing);
    player.musicSelectionFeedback.value = null;
    await tester.pump();
    expect(notice, findsOneWidget);
    player.alternateReady.value = false;
    await tester.pump();
    expect(notice, findsNothing);
  });

  testWidgets('a staged selection offers versions above the browsing page',
      (tester) async {
    const offer = Video(
        videoId: 'otherupload',
        title: 'Song (Audio)',
        author: 'Singer - Topic',
        lengthSeconds: 182);
    await pump(tester,
        child: const MusicSelectionFeedback(child: Text('Browsing')));
    player.musicSelectionFeedback.value = const MusicSelectionStatus(
        MusicSelectionOccurrence(source: 'search', id: 'song', title: 'Song'),
        failed: true);
    player.stagedUpload = true;
    player.uploadChoices.value = const [offer];
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose another version'));
    await tester.pumpAndSettle();
    expect(player.chosenUpload, isNull);
    await tester.tap(find.text('Song (Audio)'));
    await tester.pumpAndSettle();
    expect(player.chosenUpload, same(offer));
    expect(find.text('Browsing'), findsOneWidget);
    expect(find.byType(MaterialBanner), findsNothing);
  });

  testWidgets(
      'a failed streaming selection offers backup without blocking the page',
      (tester) async {
    var taps = 0;
    await pump(tester,
        child: MusicSelectionFeedback(
            child: Center(
                child: TextButton(
                    onPressed: () => taps++,
                    child: const Text('Artist page')))));
    player.offerBackupOnSelectionFailure = true;
    player.musicSelectionFailureRevision.value++;
    await tester.pumpAndSettle();
    await tester.tap(find.text('Artist page'));
    expect(taps, 1);
    final action = find.text('Playback backup instance');
    expect(action.hitTestable(), findsOneWidget);
    await openBackupEditor(tester);
    expect(player.state.currentlyPlaying, song);
  });

  testWidgets('a failed song selection reports above the visible player route',
      (tester) async {
    var actions = 0;
    // A listener mounting after an earlier failure should not replay it.
    player.musicSelectionFailureRevision.value++;
    await pump(tester,
        child: const MusicSelectionFeedback(child: Text('Playing')));
    expect(find.byType(SnackBar), findsNothing);
    final original = player.state.currentlyPlaying;
    final context = tester.element(find.text('Playing'));
    unawaited(Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => Scaffold(
          body: Center(
              child: TextButton(
        onPressed: () => actions++,
        child: const Text('Artist page'),
      ))),
    )));
    await tester.pumpAndSettle();
    for (var i = 1; i <= 2; i++) {
      player.musicSelectionFailureRevision.value++;
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text(AppLocalizations.of(context)!.musicPlaybackError),
          findsOneWidget);
      await tester.tap(find.text('Artist page'));
      expect(actions, i);
      expect(player.state.currentlyPlaying, same(original));
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
    }
  });

  testWidgets('restore previous queue follows the current offer across routes',
      (tester) async {
    final offers = ValueNotifier<Object?>(null);
    addTearDown(offers.dispose);
    final restored = <Object>[];
    await pump(tester,
        child: PreviousMusicQueueAction(
            offers: offers,
            restore: (offer) async {
              restored.add(offer);
              offers.value = null;
              return true;
            },
            child: Center(
                child: TextButton(
                    autofocus: true,
                    onPressed: () {},
                    child: const Text('Playing')))));
    var taps = 0;
    final context = tester.element(find.text('Playing'));
    unawaited(Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => Scaffold(
          body: Center(
              child: TextButton(
                  onPressed: () => taps++, child: const Text('Artist page')))),
    )));
    await tester.pumpAndSettle();
    final action = find.text('Restore previous queue');
    expect(action, findsNothing);
    offers.value = Object();
    await tester.pumpAndSettle();
    final stale = tester.widget<ElevatedButton>(
        find.byWidgetPredicate((widget) => widget is ElevatedButton));
    await tester.tap(find.text('Artist page'));
    expect(taps, 1);
    offers.value = null;
    await tester.pumpAndSettle();
    expect(action, findsNothing);
    final fresh = Object();
    offers.value = fresh;
    await tester.pumpAndSettle();
    stale.onPressed!();
    expect(restored, isEmpty);
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(restored, [same(fresh)]);
    expect(action, findsNothing);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    final tvOffer = Object();
    offers.value = tvOffer;
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(restored, [same(fresh), same(tvOffer)]);
  });

  Future<void> tap(WidgetTester tester, String key) async {
    final target = find.byKey(ValueKey(key));
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
    await tester.pump();
    if (key == 'music-player-queue' || key == 'music-player-close-queue') {
      await tester.pumpAndSettle();
    }
  }

  Future<void> startQueueSelection(WidgetTester tester, Finder row) async {
    await tap(tester, 'music-queue-select-mode');
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pump();
  }

  Future<void> pressAndroidBack(WidgetTester tester) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.navigation.name,
      SystemChannels.navigation.codec
          .encodeMethodCall(const MethodCall('popRoute')),
      null,
    );
    await tester.pumpAndSettle();
  }

  Future<void> skipSponsor(WidgetTester tester, {int start = 10}) async {
    await tester.runAsync(() async {
      if (!settings.state.useSponsorBlock) {
        await settings.setUseSponsorBlock(true);
      }
      await player.setSponsorBlock(
          preparedTypes: [
            SponsorSegmentType.sponsor,
            SponsorSegmentType.musicOffTopic
          ],
          prepared: Future.value([
            SponsorSegment('skip', [start.toDouble(), start + 5.0],
                SponsorSegmentType.musicOffTopic),
          ]));
      await player.onProgress(Duration(seconds: start));
    });
    await tester.pump();
    await tester.pump();
  }

  Future<_MusicVideoCatalog> seedVideoSong(WidgetTester tester,
      {bool downloadOnly = false}) async {
    final previous = musicCatalogService;
    final catalog = _MusicVideoCatalog();
    musicCatalogService = catalog;
    addTearDown(() => musicCatalogService = previous);
    await tester.runAsync(() async {
      await db
          .upsertServer(const Server(url: 'https://inv.example', inUse: true));
      await app.initState();
    });
    final source = song.copyWith(
        videoId: 'musicArt001',
        queueEntryId: 'occurrence-1',
        downloadPlaybackOnly: downloadOnly,
        playbackConnection: BackendPlayback(app.state.server!));
    await player.seed(player.state
        .copyWith(videos: [source, next], currentlyPlaying: source));
    return catalog;
  }

  Video clipFor(Video original) => Video(
          videoId: 'musicVid001',
          title: 'Song (Official Video)',
          lengthSeconds: original.lengthSeconds,
          playbackConnection: original.playbackConnection,
          formatStreams: [
            FormatStream('https://inv.example/visual.mp4', '18', 'video/mp4',
                'medium', 'mp4', 'h264', '360p', '360p', '640x360')
          ]);
  const videoToggleKey = 'music-player-video-toggle';
  final videoToggle = find.byKey(const ValueKey(videoToggleKey));
  const videoRetryKey = 'music-player-video-retry';
  final videoRetry = find.byKey(const ValueKey(videoRetryKey));
  final videoSurface = find.byKey(const ValueKey('music-player-video'));

  testWidgets('music video automatically recovers from a temporary timeout',
      (tester) async {
    final catalog = await seedVideoSong(tester);
    await pump(tester);
    final first = catalog.requests.single;
    first.result.completeError(TimeoutException('offline'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(catalog.requests, hasLength(1));
    await tester.pump(const Duration(seconds: 1));
    expect(catalog.requests, hasLength(2));
    final retry = catalog.requests.last;
    expect(retry.song, first.song);
    retry.result.complete(clipFor(first.song));
    await tester.pumpAndSettle();
    expect(videoToggle, findsOneWidget);
    expect(videoRetry, findsNothing);
    expect(player.musicPlayRequests, isEmpty);
  });

  testWidgets('music video automatically retries only once after a cooldown',
      (tester) async {
    final catalog = await seedVideoSong(tester);
    await pump(tester);
    catalog.requests.single.result.completeError(InvidiousServiceError(
        'Too many requests',
        statusCode: 429,
        retryAfter: const Duration(seconds: 5)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(tester.widget<IconButton>(videoRetry).onPressed, isNull);
    expect(catalog.requests, hasLength(1));
    await tester.pump(const Duration(seconds: 3));
    expect(catalog.requests, hasLength(2));
    catalog.requests.last.result.completeError(TimeoutException('offline'));
    await tester.pump();
    await tester.pump(const Duration(minutes: 1));
    expect(catalog.requests, hasLength(2));
    expect(tester.widget<IconButton>(videoRetry).onPressed, isNotNull);
  });

  testWidgets('minimizing cancels a scheduled music video retry',
      (tester) async {
    final catalog = await seedVideoSong(tester);
    await pump(tester);
    catalog.requests.single.result.completeError(TimeoutException('offline'));
    await tester.pumpAndSettle();
    expect(videoRetry, findsOneWidget);
    await player.seed(player.state.copyWith(isMini: true));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    expect(catalog.requests, hasLength(1));
  });

  testWidgets('music video timeout offers an explicit retry on the same song',
      (tester) async {
    final catalog = await seedVideoSong(tester);
    await pump(tester);
    final first = catalog.requests.single;
    first.result.completeError(TimeoutException('offline'));
    await tester.pumpAndSettle();
    expect(videoToggle, findsNothing);
    expect(videoRetry, findsOneWidget);
    expect(catalog.requests, hasLength(1));
    await tap(tester, videoRetryKey);
    expect(catalog.requests, hasLength(2));
    expect(videoRetry, findsNothing);
    catalog.requests.last.result.complete(clipFor(first.song));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    expect(catalog.requests, hasLength(2));
    expect(videoToggle, findsOneWidget);
    expect(videoRetry, findsNothing);
    expect(player.musicPlayRequests, isEmpty);
  });

  testWidgets('music video retry respects Retry-After and a confirmed no match',
      (tester) async {
    final catalog = await seedVideoSong(tester);
    await pump(tester);
    catalog.requests.single.result.completeError(InvidiousServiceError(
        'Too many requests',
        statusCode: 429,
        retryAfter: const Duration(seconds: 5)));
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(videoRetry).onPressed, isNull);
    await tester.pump(const Duration(seconds: 5));
    expect(catalog.requests, hasLength(1));
    await tap(tester, videoRetryKey);
    expect(catalog.requests, hasLength(2));
    catalog.requests.last.result.complete(null);
    await tester.pumpAndSettle();
    expect(videoToggle, findsNothing);
    expect(videoRetry, findsNothing);
  });

  for (final television in [false, true]) {
    testWidgets('music video switches only the artwork (TV: $television)',
        (tester) async {
      final catalog = await seedVideoSong(tester);
      final mountedIds = <String>[];
      await pump(tester,
          size: television ? const Size(960, 640) : const Size(320, 568),
          scale: television ? 1 : 1.8,
          child: MusicPlayer(
              television: television,
              videoSurfaceBuilder: (video, _) {
                mountedIds.add(video.videoId);
                return const SizedBox.expand();
              }));
      expect(videoToggle, findsNothing);
      final request = catalog.requests.single;
      expect(request.song, player.state.currentlyPlaying);
      expect(request.isCurrent(), isTrue);
      final clip = clipFor(request.song);
      request.result.complete(clip);
      await tester.pumpAndSettle();
      final lyrics = find.byKey(const ValueKey('music-player-lyrics'));
      await tester.ensureVisible(videoToggle);
      await tester.pumpAndSettle();
      expect(lyrics.hitTestable(), findsOneWidget);
      expect(videoToggle.hitTestable(), findsOneWidget);
      expect(find.byTooltip('Show music video'), findsOneWidget);
      if (television) {
        expect(
            (tester.getCenter(videoToggle) - tester.getCenter(lyrics)).distance,
            lessThan(160));
        final icon =
            find.descendant(of: videoToggle, matching: find.byType(Icon));
        Focus.of(tester.element(icon)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        expect(
            find.descendant(
                of: find.byKey(const ValueKey('music-queue-footer')),
                matching: lyrics),
            findsOneWidget);
        await tester.tap(videoToggle);
      }
      await tester.pumpAndSettle();
      expect(mountedIds, contains(clip.videoId));
      expect(videoSurface, findsOneWidget);
      expect(tester.getRect(videoSurface),
          tester.getRect(find.byKey(const ValueKey('music-player-artwork'))));
      expect(find.byTooltip('Show cover art'), findsOneWidget);
      final before = player.state;
      const elapsed = Duration(seconds: 42);
      await player.seed(before.copyWith(position: elapsed));
      await tester.pumpAndSettle();
      expect(catalog.requests, hasLength(1));
      expect(videoSurface, findsOneWidget);
      await tap(tester, videoToggleKey);
      expect(videoSurface, findsNothing);
      expect(find.byTooltip('Show music video'), findsOneWidget);
      expect(player.state.currentQueueId, before.currentQueueId);
      expect(player.state.playQueue, orderedEquals(before.playQueue));
      expect(player.state.position, elapsed);
      expect(player.state.isPlaying, before.isPlaying);
      expect(player.musicPlayRequests, isEmpty);
      expect(player.sought, isNull);
      await tap(tester, 'music-player-lyrics');
      await tester.pumpAndSettle();
      expect(find.text('Enable LRCLIB lyrics?'), findsOneWidget);
      await pressAndroidBack(tester);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('resizing between phone and tablet keeps the inline song video',
      (tester) async {
    final catalog = await seedVideoSong(tester);
    await pump(tester,
        size: const Size(960, 640),
        child: MusicPlayer(
            videoSurfaceBuilder: (_, __) => const SizedBox.expand()));
    final lookup = catalog.requests.single;
    lookup.result.complete(clipFor(lookup.song));
    await tester.pumpAndSettle();
    await tap(tester, videoToggleKey);
    final surface = tester.element(videoSurface);
    expect(find.byType(MusicQueue), findsOneWidget);
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(catalog.requests, hasLength(1));
    expect(tester.element(videoSurface), same(surface));
    expect(find.byTooltip('Show cover art'), findsOneWidget);
    tester.view.physicalSize = const Size(960, 640);
    await tester.pumpAndSettle();
    expect(find.byType(MusicQueue), findsOneWidget);
    expect(catalog.requests, hasLength(1));
    expect(tester.element(videoSurface), same(surface));
  });

  testWidgets('music video drops a late match for another queue occurrence',
      (tester) async {
    final catalog = await seedVideoSong(tester);
    await pump(tester);
    final first = catalog.requests.single;
    final second = first.song.copyWith(queueEntryId: 'occurrence-2');
    await player.seed(player.state.copyWith(
        videos: [first.song, second, next], currentlyPlaying: second));
    await tester.pumpAndSettle();
    expect(first.isCurrent(), isFalse);
    expect(catalog.requests, hasLength(2));
    expect(catalog.requests.last.isCurrent(), isTrue);
    first.result.complete(clipFor(first.song));
    await tester.pumpAndSettle();
    expect(videoToggle, findsNothing);
    catalog.requests.last.result.complete(null);
    await tester.pumpAndSettle();
    expect(videoToggle, findsNothing);
    expect(videoSurface, findsNothing);
  });

  testWidgets(
      'new filters retire a cached video on toggle and a song on resume',
      (tester) async {
    final catalog = await seedVideoSong(tester);
    var surfaces = 0;
    await pump(tester, child: MusicPlayer(videoSurfaceBuilder: (_, __) {
      surfaces++;
      return const SizedBox.expand();
    }));
    final request = catalog.requests.single;
    request.result.complete(clipFor(request.song));
    await tester.pumpAndSettle();
    expect(videoToggle, findsOneWidget);
    await tester
        .runAsync(() => db.saveFilter(VideoFilter(value: 'Official Video')));
    await tap(tester, videoToggleKey);
    expect(surfaces, 0);
    expect(videoToggle, findsNothing);

    // A different visual can still accompany the same unfiltered recording.
    final fresh = catalog.requests.last;
    expect(fresh, isNot(request));
    fresh.result
        .complete(clipFor(request.song).copyWith(title: 'Another visual'));
    await tester.pumpAndSettle();
    await tap(tester, videoToggleKey);
    expect(videoSurface, findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    addTearDown(() => tester.binding
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    await tester
        .runAsync(() => db.saveFilter(VideoFilter(value: request.song.title!)));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(videoToggle, findsNothing);
    expect(videoSurface, findsNothing);
    expect(catalog.requests, hasLength(2));
    expect(player.state.currentQueueId, request.song.queueEntryId);
  });

  testWidgets('a community filter revision retires the current video lookup',
      (tester) async {
    final catalog = await seedVideoSong(tester);
    await pump(tester);
    final stale = catalog.requests.single;
    await tester.runAsync(communityFilters.reloadForProfile);
    expect(stale.isCurrent(), isFalse);
    await tester.pump();
    final current = catalog.requests.last;
    expect(current, isNot(stale));
    stale.result.complete(clipFor(stale.song));
    current.result.complete(null);
    await tester.pumpAndSettle();
    expect(videoToggle, findsNothing);
  });

  testWidgets('optional music video lookup yields to selected audio startup',
      (tester) async {
    final catalog = await seedVideoSong(tester);
    final owner = Object();
    final startup = Object();
    MusicStartupPriority.begin(owner, startup);
    addTearDown(() => MusicStartupPriority.end(owner, startup));
    await pump(tester);
    expect(catalog.requests, isEmpty);
    MusicStartupPriority.end(owner, startup);
    await tester.pumpAndSettle();
    final stale = catalog.requests.single;

    MusicStartupPriority.begin(owner, startup);
    expect(stale.isCurrent(), isFalse);
    stale.result.complete(clipFor(stale.song));
    await tester.pumpAndSettle();
    expect(videoToggle, findsNothing);
    expect(catalog.requests, hasLength(1));

    MusicStartupPriority.end(owner, startup);
    await tester.pumpAndSettle();
    expect(catalog.requests, hasLength(2));
    final fresh = catalog.requests.last;
    fresh.result.complete(clipFor(fresh.song));
    await tester.pumpAndSettle();
    expect(videoToggle, findsOneWidget);
  });

  testWidgets('music video lookup starts when the playing song is hydrated',
      (tester) async {
    final catalog = await seedVideoSong(tester);
    final hydrated = player.state.currentlyPlaying!;
    final placeholder = hydrated.copyWith(playbackConnection: null);
    await player.seed(player.state.copyWith(currentlyPlaying: placeholder));
    await pump(tester);
    expect(catalog.requests, isEmpty);
    await player.seed(player.state.copyWith(currentlyPlaying: hydrated));
    await tester.pumpAndSettle();
    final request = catalog.requests.single;
    expect(request.song.playbackConnection, hydrated.playbackConnection);
    request.result.complete(clipFor(hydrated));
    await tester.pumpAndSettle();
    expect(videoToggle, findsOneWidget);
  });

  testWidgets('music video failure restores the cover without restarting audio',
      (tester) async {
    final catalog = await seedVideoSong(tester);
    late VoidCallback failVideo;
    await pump(tester, child: MusicPlayer(videoSurfaceBuilder: (_, onFailure) {
      failVideo = onFailure;
      return const SizedBox.expand();
    }));
    final request = catalog.requests.single;
    request.result.complete(clipFor(request.song));
    await tester.pumpAndSettle();
    final before = player.state;
    await tap(tester, videoToggleKey);
    expect(videoSurface, findsOneWidget);
    failVideo();
    await tester.pumpAndSettle();
    expect(videoSurface, findsNothing);
    expect(find.byKey(const ValueKey('music-player-artwork')), findsOneWidget);
    expect(player.state.currentQueueId, before.currentQueueId);
    expect(player.state.playQueue, orderedEquals(before.playQueue));
    expect(player.state.position, before.position);
    expect(player.state.isPlaying, before.isPlaying);
    expect(player.musicPlayRequests, isEmpty);
    expect(player.sought, isNull);
  });

  testWidgets('minimizing the player retires a pending music video lookup',
      (tester) async {
    final catalog = await seedVideoSong(tester);
    await pump(tester);
    final original = catalog.requests.single;
    await player.seed(player.state.copyWith(isMini: true));
    await tester.pumpAndSettle();
    expect(original.isCurrent(), isFalse);
    original.result.complete(clipFor(original.song));
    await tester.pumpAndSettle();
    expect(videoToggle, findsNothing);
    expect(videoSurface, findsNothing);
    expect(catalog.requests, hasLength(1));
    await player.seed(player.state.copyWith(isMini: false));
    await tester.pumpAndSettle();
    final reopened = catalog.requests.last;
    expect(reopened, isNot(original));
    expect(reopened.isCurrent(), isTrue);
    reopened.result.complete(null);
    await tester.pumpAndSettle();
    expect(videoToggle, findsNothing);
  });

  testWidgets('a retired music video cannot interrupt the next song',
      (tester) async {
    final catalog = await seedVideoSong(tester);
    late VoidCallback failCurrent;
    await pump(tester, child: MusicPlayer(videoSurfaceBuilder: (_, onFailure) {
      failCurrent = onFailure;
      return const SizedBox.expand();
    }));
    final first = catalog.requests.single;
    first.result.complete(clipFor(first.song));
    await tester.pumpAndSettle();
    await tap(tester, videoToggleKey);
    final lateFailure = failCurrent;
    final second = next.copyWith(
        videoId: 'musicArt002',
        queueEntryId: 'occurrence-2',
        playbackConnection: first.song.playbackConnection);
    await player.seed(player.state
        .copyWith(videos: [first.song, second], currentlyPlaying: second));
    await tester.pumpAndSettle();
    expect(videoSurface, findsNothing);
    expect(videoToggle, findsNothing);
    final request = catalog.requests.last;
    expect(request.song, second);
    request.result.complete(clipFor(second).copyWith(videoId: 'musicVid002'));
    await tester.pumpAndSettle();
    await tap(tester, videoToggleKey);
    lateFailure();
    await tester.pumpAndSettle();
    expect(videoSurface, findsOneWidget);
    expect(player.state.currentlyPlaying, second);
    expect(player.musicPlayRequests, isEmpty);
  });

  Future<List<LocalMusicTrack>> seedDeviceQueue(WidgetTester tester,
      {String? embeddedArt,
      String? albumKey,
      bool allowRename = false,
      bool allowPlaylistSave = false,
      Future<Object?> Function(MethodCall)? readLyrics}) async {
    const channel = MethodChannel('com.github.dvbeckwitt.videre/local_music');
    const tree =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic';
    final messenger = tester.binding.defaultBinaryMessenger;
    Map<String, String>? folder;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getFolder':
          return folder;
        case 'pickFolder':
          return folder = {'uri': tree, 'name': 'Music'};
        case 'checkFolderAccess':
          return folder != null && call.arguments['treeUri'] == tree;
        case 'listTracks':
          expect(call.arguments['treeUri'], tree);
          return [
            for (final name in ['Intro', 'Finale'])
              {
                'uri': '$tree/document/primary%3AMusic%2F$name.ogg',
                'title': name,
                'artist': 'Device artist',
                'album': 'Device album',
                if (albumKey != null) 'albumKey': albumKey,
                if (allowPlaylistSave)
                  'visibilityKey': (name == 'Intro' ? 'a' : 'b') * 64,
                'durationMs': 180000,
                if (allowRename) 'fileName': '$name.ogg',
                if (allowRename) 'canRename': true,
                if (name == 'Finale' && embeddedArt != null)
                  'artPath': embeddedArt,
              }
          ];
        case 'readTrackLyrics':
          return readLyrics?.call(call);
        case 'forgetFolder':
          folder = null;
          return null;
        default:
          throw UnsupportedError(call.method);
      }
    });
    final library = LocalMusicLibrary.instance;
    addTearDown(() async {
      await library.disable();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await tester.runAsync(() async {
      player.enqueueZone = Zone.current;
      await setCommunityCoverArtEnabled(true);
      await setLrclibEnabled(true);
      expect(await library.chooseFolder(), isTrue);
    });
    final tracks = library.tracks;
    expect(tracks.map((track) => track.title), ['Intro', 'Finale']);
    final entries = [
      for (final track in tracks) localMusicPlaybackEntry(track, db.profileId),
    ];
    await player.seed(player.state.copyWith(
        videos: [],
        currentlyPlaying: null,
        offlineVideos: entries,
        offlineCurrentlyPlaying: entries.first,
        playQueue: ListQueue.of([entries.last.videoId])));
    return tracks;
  }

  testWidgets('device seek buttons follow the slider across file changes',
      (tester) async {
    final tracks = await seedDeviceQueue(tester);
    player.seekZone = await tester.runAsync(() async => Zone.current);
    await pump(tester, size: const Size(390, 844));
    await tester.pumpAndSettle();
    void expectSeeking(bool enabled) {
      expect(
          tester
                  .widget<Slider>(
                      find.byKey(const ValueKey('music-player-progress')))
                  .onChanged !=
              null,
          enabled);
      for (final icon in [Icons.fast_rewind, Icons.fast_forward]) {
        expect(
            tester
                    .widget<IconButton>(find.widgetWithIcon(IconButton, icon))
                    .onPressed !=
                null,
            enabled);
      }
    }

    expectSeeking(true);
    final initial = player.state;
    final file = localMusicPlaybackEntry(tracks.first, db.profileId,
        occurrenceId: 'device:open:42');
    await player.seed(
        initial.copyWith(offlineCurrentlyPlaying: file, offlineVideos: [file]));
    await tester.pumpAndSettle();
    expectSeeking(false);
    await player.seed(initial);
    await tester.pumpAndSettle();
    expectSeeking(true);
    final forward = find.widgetWithIcon(IconButton, Icons.fast_forward);
    await tester.ensureVisible(forward);
    await tester.pumpAndSettle();
    expect(forward.hitTestable(), findsOneWidget);
    final oldCallback = tester.widget<IconButton>(forward).onPressed!;
    final held = await tester.startGesture(tester.getCenter(forward));
    await tester.pump();
    await player.seed(
        initial.copyWith(offlineCurrentlyPlaying: initial.offlineVideos.last));
    await tester.pump();
    await held.up();
    await tester.pump();
    expect(player.sought, isNull);
    oldCallback();
    expect(player.sought, isNull);
    await tester.tap(forward);
    await tester.pump();
    expect(player.sought, isNotNull);
    await tester.pump(const Duration(seconds: 1));
  });

  for (final wide in [false, true]) {
    testWidgets(
        'Wave defers hidden tracks until Now Playing returns, wide=$wide',
        (tester) async {
      final tracks = await seedDeviceQueue(tester);
      final first = tracks.first.uri;
      final second = tracks.last.uri;
      final revisions = <String>[];
      final extracts = <String>[];
      void expectReads(List<String> uris) {
        expect(extracts, uris);
        expect(revisions, uris);
      }

      mockWaveform((call) async {
        if (call.method == 'cancel') return null;
        final uri = call.arguments['uri'] as String;
        if (call.method == 'revision') {
          revisions.add(uri);
          return null;
        }
        expect(call.method, 'extract');
        extracts.add(uri);
        return List.filled(
            call.arguments['binCount'] as int, uri == first ? .25 : .75);
      });
      MountedMusicWaveform recording(String uri, int revision) => (
            source: (uri: Uri.parse(uri), startUs: null, endUs: null),
            revision: revision,
            duration: const Duration(minutes: 3),
          );
      final audio = _MountedWaveformAudio()
        ..mountedMusicWaveform = recording(first, 1);
      Future<void> playTrack(int index, int revision) async {
        audio.mountedMusicWaveform = recording(tracks[index].uri, revision);
        await player.seed(player.state.copyWith(
            offlineCurrentlyPlaying: player.state.offlineVideos[index]));
        await tester.pumpAndSettle();
      }

      player.manualMusicPreparer = audio;
      await tester.runAsync(() => MusicScrubberStyle.wave.save(db));
      await pump(tester,
          size: wide ? const Size(1024, 720) : const Size(390, 844));
      await tester.pumpAndSettle();
      final scrubber = find.byType(MusicPlayerScrubber);
      List<double>? peaks() =>
          tester.widget<MusicPlayerScrubber>(scrubber).waveformPeaks;
      final initial = peaks();
      expect(initial?.first, .25);
      if (!wide) {
        await tap(tester, 'music-player-queue');
        await tap(tester, 'music-player-close-queue');
        expect(peaks(), same(initial));
        await tap(tester, 'music-player-queue');
      }
      expect(find.byType(MusicQueue), findsOneWidget);
      await playTrack(1, 2);
      if (!wide) {
        expectReads([first]);
        expect(peaks(), isNull);
        await tap(tester, 'music-player-close-queue');
      }
      expectReads([first, second]);
      expect(peaks()?.first, .75);

      final navigator = Navigator.of(tester.element(scrubber));
      unawaited(navigator
          .push<void>(MaterialPageRoute(builder: (_) => const Scaffold())));
      await tester.pumpAndSettle();
      await playTrack(0, 3);
      await playTrack(1, 4);
      await playTrack(0, 5);
      expectReads([first, second]);
      navigator.pop();
      await tester.pumpAndSettle();
      expectReads([first, second, first]);
      expect(peaks()?.first, .25);

      final binding = tester.binding;
      final lifecycle = binding.lifecycleState;
      addTearDown(() => binding.handleAppLifecycleStateChanged(
          lifecycle ?? AppLifecycleState.resumed));
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await playTrack(1, 6);
      expectReads([first, second, first]);
      expect(peaks(), isNull);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      final resumed = peaks();
      expect(resumed?.first, .75);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(peaks(), same(resumed));
      expectReads([first, second, first, second]);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  const songActionsTrack = Video(
      videoId: 'actionSong1',
      indexId: 'source-membership-1',
      title: 'Action song',
      lengthSeconds: 180,
      musicMetadata: MusicMetadata(title: 'Action song', artist: 'Singer'));
  const songActionsNext = Video(
      videoId: 'actionSong2',
      indexId: 'source-membership-2',
      title: 'Following song',
      lengthSeconds: 180,
      musicMetadata: MusicMetadata(title: 'Following song', artist: 'Singer'));
  const songActionsPlaylist = Playlist(
      playlistId: 'local:action-source',
      title: 'Action source',
      author: '',
      videoCount: 2,
      videos: [songActionsTrack, songActionsNext]);
  const songActionsOther = Playlist(
      playlistId: 'local:action-other',
      title: 'Other list',
      author: '',
      videoCount: 0);
  final songActionsButton =
      find.byKey(const ValueKey('music-player-song-actions'));
  final likeButton = find.byKey(const ValueKey('music-player-like'));
  final passageShortcut =
      find.byKey(const ValueKey('music-player-passage-shortcut'));
  final namedRemoval = find.text('Remove from Action source');

  testWidgets('device video pairing reloads and a missing file keeps audio',
      (tester) async {
    final tracks = await seedDeviceQueue(tester);
    const channel =
        MethodChannel('com.github.dvbeckwitt.videre/local_music_video');
    const uri = 'content://fixture.documents/document/local-video';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Map<String, Object>? pairing;
    var picks = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.arguments['profileId'], db.profileId);
      expect(call.arguments['recordingId'], tracks.first.playbackId);
      if (const {'open', 'setOffset', 'remove'}.contains(call.method)) {
        expect(call.arguments['expectedUri'], uri);
      }
      switch (call.method) {
        case 'get':
          return pairing;
        case 'pick':
          if (++picks == 1) return null;
          return pairing = {'uri': uri, 'name': 'Concert.mp4', 'offsetMs': 0};
        case 'open':
          return false;
        case 'setOffset':
          pairing!['offsetMs'] = call.arguments['offsetMs'] as int;
          return true;
        case 'remove':
          pairing = null;
          return true;
        default:
          throw UnsupportedError(call.method);
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Future<void> openPairingMenu() async {
      await tap(tester, 'music-player-song-actions');
      await tester.pumpAndSettle();
      await tap(tester, 'music-player-local-video-menu');
      await tester.pumpAndSettle();
    }

    await pump(tester);
    final original = player.state;
    await openPairingMenu();
    expect(videoToggle, findsNothing);
    await openPairingMenu();
    expect(videoToggle, findsOneWidget);

    await tap(tester, videoToggleKey);
    await tester.pumpAndSettle();
    expect(find.textContaining('This video is unavailable'), findsOneWidget);
    expect(videoSurface, findsNothing);
    expect(player.state.currentQueueId, original.currentQueueId);
    expect(player.state.position, original.position);
    expect(player.state.isPlaying, original.isPlaying);

    await openPairingMenu();
    expect(find.text('Concert.mp4'), findsOneWidget);
    await tester.tap(find.text('Video sync offset'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '-2,125');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(pairing!['offsetMs'], -2125);

    await tester.pumpWidget(const SizedBox.shrink());
    await pump(tester);
    await tester.pumpAndSettle();
    expect(videoToggle, findsOneWidget);
    await openPairingMenu();
    await tester.tap(find.text('Video sync offset'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text,
        '-2.125');
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    await openPairingMenu();
    await tester.tap(find.text('Remove video pairing'));
    await tester.pumpAndSettle();
    expect(pairing, isNull);
    expect(videoToggle, findsNothing);
    expect(tester.takeException(), isNull);
  });

  Future<void> storeActionPlaylists(Playlist source, Playlist other) =>
      db.saveSetting(SettingsValue(localPlaylistsSetting,
          jsonEncode([source.toJson(), other.toJson()])));

  Iterable<String> actionPlaylistEntries(Playlist playlist,
          {String? profile}) =>
      service
          .getLocalPlaylists(
              database: profile == null ? db : db.forProfile(profile))
          .singleWhere((saved) => saved.playlistId == playlist.playlistId)
          .videos
          .map((video) => video.videoId);

  Future<void> playActionPlaylist(Playlist playlist) async {
    await player.playPlaylist(playlist.videos,
        reference: PlaylistReference.forPlaylist(playlist, db),
        fromMusic: true,
        audio: true,
        startAt: const Duration(seconds: 25));
    player.setEvent(const MediaEvent(state: MediaState.ready));
    expect(
        player.state.currentlyPlaying?.videoId, playlist.videos.first.videoId);
  }

  Future<void> seedSongActions(WidgetTester tester,
      {Playlist source = songActionsPlaylist,
      Playlist other = songActionsOther,
      int? lengthSeconds}) async {
    final previousService = service;
    service = _ReleasePlaybackService(lengthSeconds: lengthSeconds);
    addTearDown(() => service = previousService);
    await tester.runAsync(() async {
      player.audioSession = await AudioSession.instance;
      await storeActionPlaylists(source, other);
      await playActionPlaylist(source);
    });
    await pump(tester, size: const Size(360, 680));
    await tester.pumpAndSettle();
  }

  Future<void> openSongActions(WidgetTester tester) async {
    expect(songActionsButton.hitTestable(), findsOneWidget);
    expect(find.byTooltip('Song actions'), findsOneWidget);
    await tester.runAsync(() => tester.tap(songActionsButton));
    await tester.pumpAndSettle();
  }

  Future<void> revealSongAction(WidgetTester tester, Finder action) async {
    expect(action, findsOneWidget);
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    expect(action.hitTestable(), findsOneWidget);
  }

  Future<void> tapSongAction(WidgetTester tester, Finder action) async {
    await revealSongAction(tester, action);
    await tester.runAsync(() async {
      await tester.tap(action);
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
  }

  Future<void> chooseAndWait(
      WidgetTester tester, Finder action, bool Function() changed) async {
    expect(action.hitTestable(), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(action);
      await tester.pump();
      await Future.doWhile(() async {
        if (changed()) return false;
        await Future<void>.delayed(const Duration(milliseconds: 1));
        return true;
      }).timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
  }

  Future<void> loadRoboto(WidgetTester tester, String family) {
    // The widget runner's Ahem font has uniform glyph widths. Use the pinned
    // SDK's Android Material font to check whether the user can read the label.
    return tester.runAsync(() async {
      final font = FontLoader(family)
        ..addFont(File('submodules/flutter/engine/src/flutter/txt/third_party/'
                'fonts/Roboto-Regular.ttf')
            .readAsBytes()
            .then(ByteData.sublistView));
      await font.load();
    });
  }

  testWidgets('Song actions label fits compact phones and scales accessibly',
      (tester) async {
    const family = 'SongActionsTestRoboto';
    await loadRoboto(tester, family);
    final label = find.descendant(
        of: songActionsButton, matching: find.text('Song actions'));
    for (final width in [320.0, 360.0]) {
      await pump(tester, size: Size(width, 680), fontFamily: family);
      expect(songActionsButton.hitTestable(), findsOneWidget);
      expect(label, findsOneWidget);
      expect(tester.renderObject<RenderParagraph>(label).didExceedMaxLines,
          isFalse);
    }

    await pump(tester,
        size: const Size(320, 680), scale: 2.5, fontFamily: family);
    expect(label, findsNothing);
    expect(songActionsButton.hitTestable(), findsOneWidget);
    expect(find.byTooltip('Song actions'), findsOneWidget);
    final data = tester.getSemantics(songActionsButton).getSemanticsData();
    expect([data.label, data.tooltip], contains('Song actions'));
    await revealSongAction(tester, likeButton);
    expect(find.byTooltip('Like song'), findsOneWidget);
    await revealSongAction(tester, passageShortcut);
    expect(find.byTooltip('Passage bookmarks'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'full-screen Like toggles the current catalog song in its profile',
      (tester) async {
    await seedSongActions(tester);
    final library = MusicLibraryService.forProfile(db, db.profileId);
    final other = (await tester.runAsync(() => db.createProfile('Other')))!;
    final otherLibrary = MusicLibraryService.forProfile(db, other.id);
    final id = songActionsTrack.videoId;
    await tester
        .runAsync(() => library.save(MusicLibraryEntry.song(songActionsTrack)));
    await tester.pumpAndSettle();
    final occurrence = player.state.currentQueueId;
    final upcoming = player.state.playQueue.toList();

    await revealSongAction(tester, likeButton);
    expect(find.byTooltip('Like song'), findsOneWidget);
    await chooseAndWait(tester, likeButton, () => library.isLiked(id));
    expect(find.byTooltip('Unlike song'), findsOneWidget);
    expect(otherLibrary.isLiked(id), isFalse);
    await chooseAndWait(tester, likeButton, () => !library.isLiked(id));
    expect(find.byTooltip('Like song'), findsOneWidget);
    expect(library.savedSong(id), isNotNull);
    expect(player.state.currentQueueId, occurrence);
    expect(player.state.playQueue.toList(), upcoming);
    expect(player.musicRequests, isEmpty);

    await revealSongAction(tester, songActionsButton);
    await openSongActions(tester);
    expect(find.text('Add to playlist'), findsOneWidget);
    for (final label in ['Play', 'Preview song', 'Add to requests']) {
      expect(find.text(label), findsNothing);
    }
  });

  testWidgets('Song actions groups scroll on a compact phone with large text',
      (tester) async {
    await seedSongActions(tester);
    await pump(tester, size: const Size(320, 568), scale: 2.5);
    await revealSongAction(tester, songActionsButton);
    await openSongActions(tester);

    final sheet = find.byKey(const ValueKey('music-player-song-options'));
    expect(sheet, findsOneWidget);
    Finder optionText(String text) =>
        find.descendant(of: sheet, matching: find.text(text));
    expect(
        find.descendant(
            of: sheet,
            matching:
                find.byKey(const ValueKey('music-player-song-options-title'))),
        findsOneWidget);
    expect(optionText('Action song').hitTestable(), findsOneWidget);
    expect(optionText('Singer').hitTestable(), findsOneWidget);

    final scrollable =
        find.descendant(of: sheet, matching: find.byType(Scrollable));
    expect(scrollable, findsOneWidget);
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.maxScrollExtent, greaterThan(0));
    for (final heading in ['Queue', 'Library', 'Music actions']) {
      final group = optionText(heading);
      await tester.scrollUntilVisible(group, 80, scrollable: scrollable);
      expect(group.hitTestable(), findsOneWidget);
    }
    expect(position.pixels, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Song actions use a shorter sheet with paired playback controls',
      (tester) async {
    await seedSongActions(tester);
    await openSongActions(tester);

    final sheet = find.byKey(const ValueKey('music-player-song-options'));
    expect(tester.getSize(sheet).height, lessThan(680 * 0.7));
    final mix = find.byKey(const ValueKey('music-song-start-mix'));
    final next = find.byKey(const ValueKey('music-song-play-next'));
    final enqueue = find.byKey(const ValueKey('music-song-add-to-queue'));
    final (first, second) =
        mix.evaluate().isEmpty ? (next, enqueue) : (mix, next);
    expect(first.hitTestable(), findsOneWidget);
    expect(second.hitTestable(), findsOneWidget);
    expect(tester.getRect(first).right, lessThan(tester.getRect(second).left));
    expect(tester.getSize(first).height, greaterThanOrEqualTo(48));

    await revealSongAction(tester, find.text('Download audio'));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'visible Song actions add and remove only the named playlist song',
      (tester) async {
    await seedSongActions(tester);
    final before = player.state;
    await openSongActions(tester);
    for (final label in [
      'Play next',
      'Add to queue',
      'Save song',
      'Download audio',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('Play'), findsNothing);
    expect(find.text('Open artist'), findsNothing);
    await revealSongAction(tester, namedRemoval);
    expect(find.text('Remove from Other list'), findsNothing);

    await tapSongAction(tester, find.text('Add to playlist'));
    final dialog = find.byType(AlertDialog);
    final dest = find.descendant(of: dialog, matching: find.text('Other list'));
    await chooseAndWait(
        tester, dest, () => actionPlaylistEntries(songActionsOther).isNotEmpty);

    await openSongActions(tester);
    await revealSongAction(tester, namedRemoval);
    await chooseAndWait(tester, namedRemoval,
        () => actionPlaylistEntries(songActionsPlaylist).length == 1);
    expect(
        actionPlaylistEntries(songActionsPlaylist), [songActionsNext.videoId]);
    expect(actionPlaylistEntries(songActionsOther), [songActionsTrack.videoId]);
    expect(player.state.currentQueueId, before.currentQueueId);
    expect(player.state.position, before.position);
    expect(player.state.playQueue, orderedEquals(before.playQueue));
    expect(
        player.playlistReference?.playlistId, songActionsPlaylist.playlistId);
    await openSongActions(tester);
    expect(namedRemoval, findsNothing);
  });

  testWidgets('the membership editor keeps its song after playback advances',
      (tester) async {
    await seedSongActions(tester);
    await openSongActions(tester);
    await tapSongAction(tester, find.text('Manage song playlists'));
    expect(find.widgetWithText(CheckboxListTile, 'Other list'), findsOneWidget);

    await tester.runAsync(() async {
      await player.selectQueueOccurrence(player.state.playQueue.first);
      player.setEvent(const MediaEvent(state: MediaState.ready));
    });
    await tester.pumpAndSettle();
    expect(player.state.currentlyPlaying?.videoId, songActionsNext.videoId);

    final destination = find.widgetWithText(CheckboxListTile, 'Other list');
    await tester.ensureVisible(destination);
    await tester.pumpAndSettle();
    expect(destination.hitTestable(), findsOneWidget);
    await tester.tap(destination);
    await tester.pumpAndSettle();
    await chooseAndWait(tester, find.text('Apply changes'),
        () => actionPlaylistEntries(songActionsOther).isNotEmpty);
    expect(actionPlaylistEntries(songActionsOther), [songActionsTrack.videoId]);
    expect(find.text('Updated 1 playlist.'), findsOneWidget);
    expect(player.state.currentlyPlaying?.videoId, songActionsNext.videoId);
  });

  testWidgets('Song actions remove only the playing source copy of a song',
      (tester) async {
    final duplicate = songActionsTrack.copyWith(
        indexId: 'source-membership-3', title: 'Another occurrence');
    await seedSongActions(tester,
        source: songActionsPlaylist.copyWith(videoCount: 3, videos: [
          songActionsTrack,
          duplicate,
          songActionsNext,
        ]));
    final before = player.state;
    await openSongActions(tester);
    await revealSongAction(tester, namedRemoval);
    await chooseAndWait(tester, namedRemoval,
        () => actionPlaylistEntries(songActionsPlaylist).length == 2);
    final remaining = service.getLocalPlaylists().singleWhere(
        (playlist) => playlist.playlistId == songActionsPlaylist.playlistId);
    expect(remaining.videos.map((video) => video.indexId),
        [duplicate.indexId, songActionsNext.indexId]);
    expect(player.state.currentQueueId, before.currentQueueId);
    expect(player.state.position, before.position);
    await openSongActions(tester);
    expect(namedRemoval, findsNothing);
  });

  testWidgets('an appended copy of the playlist song gains no removal action',
      (tester) async {
    await seedSongActions(tester);
    final sourceOccurrence = player.state.currentQueueId;
    await tester.runAsync(() async {
      expect(await player.enqueueMusicSongs([songActionsTrack], next: true),
          isTrue);
      await player.selectQueueOccurrence(player.state.playQueue.first);
      player.setEvent(const MediaEvent(state: MediaState.ready));
    });
    await tester.pumpAndSettle();
    expect(player.state.currentlyPlaying?.videoId, songActionsTrack.videoId);
    expect(player.state.currentQueueId, isNot(sourceOccurrence));
    expect(
        player.playlistReference?.playlistId, songActionsPlaylist.playlistId);
    await openSongActions(tester);
    expect(namedRemoval, findsNothing);
    expect(find.text('Add to playlist'), findsOneWidget);
  });

  testWidgets('passage bookmark opens the exact duplicate at its timestamp', (
    tester,
  ) async {
    await seedSongActions(
      tester,
      lengthSeconds: 180,
      source: songActionsPlaylist.copyWith(
        videoCount: 3,
        videos: [
          songActionsTrack,
          songActionsTrack.copyWith(indexId: 'source-membership-3'),
          songActionsNext,
        ],
      ),
    );
    const position = Duration(milliseconds: 27139);
    final markedId = player.state.currentQueueId;
    await tester.runAsync(() async {
      player.pause();
      player.seek(position);
    });
    final target = player.captureMusicPassage()!;
    expect(target.position, position);
    final store = MusicPassageBookmarks(db, db.profileId);
    await tapSongAction(tester, passageShortcut);
    await tapSongAction(
        tester, find.byKey(const ValueKey('music-passage-bookmark-add')));
    expect(find.text('00:27.139'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('music-passage-bookmark-name')),
      'Verse',
    );
    await chooseAndWait(
      tester,
      find.text('Save'),
      () => store.list(target.recordingId).isNotEmpty,
    );
    expect(find.text('Verse'), findsOneWidget);
    final sheet = find.byKey(const ValueKey('music-passage-bookmarks-sheet'));
    Navigator.of(tester.element(sheet)).pop();
    await tester.pumpAndSettle();

    await tester.runAsync(() async {
      final duplicateId = player.state.playQueue.first;
      await player.selectQueueOccurrence(duplicateId);
      player.setEvent(const MediaEvent(state: MediaState.ready));
      expect(player.state.currentQueueId, duplicateId);
      expect(duplicateId, isNot(markedId));
      expect(player.state.currentlyPlaying?.videoId, songActionsTrack.videoId);
      player.pause();
    });
    await tester.pumpAndSettle();
    await tapSongAction(tester, passageShortcut);
    final bookmarkRoute = ModalRoute.of(tester.element(sheet))!;
    await tester.runAsync(() async {
      await tester.tap(find.text('Verse'));
      // The player publishes the new occurrence before the jump finishes.
      await bookmarkRoute.popped.timeout(const Duration(seconds: 5));
      player.setEvent(const MediaEvent(state: MediaState.ready));
    });
    await tester.pumpAndSettle();
    expect(player.state.currentQueueId, markedId);
    expect(player.state.position, position);
    expect(player.state.isPlaying, isFalse);
    expect(sheet, findsNothing);
  });

  testWidgets('TV can focus and open the passage shortcut with Select',
      (tester) async {
    await pump(tester,
        size: const Size(960, 640), child: const MusicPlayer(television: true));
    await revealSongAction(tester, passageShortcut);
    final icon =
        find.descendant(of: passageShortcut, matching: find.byType(Icon));
    final focus = Focus.of(tester.element(icon));
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('music-passage-bookmarks-sheet')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final change in [
    'current song',
    'queue',
    'profile',
    'playlist entries',
    'playlist membership',
  ]) {
    testWidgets('a Song actions menu cannot remove after changing $change',
        (tester) async {
      final other = songActionsOther
          .copyWith(videoCount: 1, videos: const [songActionsTrack]);
      await seedSongActions(tester, other: other);
      final origin = db.profileId;
      final current = player.state.currentQueueId;
      await openSongActions(tester);
      await revealSongAction(tester, namedRemoval);
      await tester.runAsync(() async {
        switch (change) {
          case 'current song':
            await player.selectQueueOccurrence(player.state.playQueue.first);
            player.setEvent(const MediaEvent(state: MediaState.ready));
            expect(player.state.currentQueueId, isNot(current));
          case 'queue':
            await playActionPlaylist(other);
            expect(player.playlistReference?.playlistId, other.playlistId);
            expect(player.state.currentQueueId, current);
          case 'profile':
            final profile = await db.createProfile('Another listener');
            await db.useProfile(profile.id);
            app.profileChanged(profile.id);
          case 'playlist entries':
            final entry = player.currentLocalPlaylistEntry!;
            final source = player.playlistReference!;
            await storeActionPlaylists(
                songActionsPlaylist.copyWith(videoCount: 3, videos: [
                  songActionsTrack.copyWith(indexId: 'source-membership-3'),
                  songActionsTrack.copyWith(indexId: 'source-membership-4'),
                  songActionsNext,
                ]),
                other);
            expect(
                service.getLocalPlaylistWithUniqueEntry(source, entry), isNull);
          case 'playlist membership':
            await service.deleteUserPlaylistVideo(
                songActionsPlaylist.playlistId, songActionsTrack.videoId);
            await service.addVideoToPlaylist(
                songActionsPlaylist.playlistId, songActionsTrack.videoId,
                video: songActionsTrack);
        }
      });
      await tester.pumpAndSettle();
      if (namedRemoval.evaluate().isNotEmpty) {
        await tapSongAction(tester, namedRemoval);
      }
      expect(actionPlaylistEntries(songActionsPlaylist, profile: origin), [
        if (change != 'playlist membership') songActionsTrack.videoId,
        if (change == 'playlist entries') songActionsTrack.videoId,
        songActionsNext.videoId,
        if (change == 'playlist membership') songActionsTrack.videoId,
      ]);
      expect(actionPlaylistEntries(other, profile: origin),
          [songActionsTrack.videoId]);
    });
  }

  testWidgets(
      'Now Playing source opens its saved playlist and a distinct album without restarting',
      (tester) async {
    const title = 'Evening playlist';
    const bonus = Video(
        videoId: 'playlist-bonus',
        title: 'Playlist bonus track',
        musicMetadata:
            MusicMetadata(title: 'Playlist bonus track', artist: 'Singer'));
    const saved = Playlist(
        playlistId: 'local:evening',
        title: title,
        author: '',
        videoCount: 2,
        videos: [song, bonus]);
    await tester.runAsync(() => db.saveSetting(
        SettingsValue(localPlaylistsSetting, jsonEncode([saved.toJson()]))));
    player.sourcePlaylist = PlaylistReference.forPlaylist(saved, db);
    player.queueTitle = saved.title;
    final previousCatalog = musicCatalogService;
    final catalog = _ReleaseCatalog();
    musicCatalogService = catalog;
    addTearDown(() => musicCatalogService = previousCatalog);
    await pump(tester, size: const Size(360, 680));
    final source = find.byKey(const ValueKey('music-playing-source'));
    expect(source.hitTestable(), findsOneWidget);
    final footer = find.byKey(const ValueKey('music-queue-footer'));
    final sleep = find.byKey(const ValueKey('music-player-sleep'));
    final sound = find.byKey(const ValueKey('music-player-sound'));
    expect(find.descendant(of: footer, matching: sleep).hitTestable(),
        findsOneWidget);
    expect(sound.hitTestable(), findsOneWidget);
    expect(tester.getRect(sound).bottom,
        lessThanOrEqualTo(tester.getTopLeft(footer).dy));
    final playlistTitle =
        find.descendant(of: source, matching: find.text(title));
    final sourceFocus = Focus.of(tester.element(playlistTitle));
    sourceFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    final localPlaylist = find.byType(MusicLibraryPage);
    expect(localPlaylist, findsOneWidget);
    final bonusSong = find.text('Playlist bonus track');
    await tester.scrollUntilVisible(bonusSong, 200,
        scrollable: find.descendant(
            of: localPlaylist,
            matching: find.byWidgetPredicate((widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down)));
    expect(bonusSong.hitTestable(), findsOneWidget);
    expect(find.text('Open playlist'), findsNothing);
    await pressAndroidBack(tester);
    expect(source.hitTestable(), findsOneWidget);
    expect(sourceFocus.hasPrimaryFocus, isTrue);
    expect(player.state.currentlyPlaying, same(song));
    expect(player.state.isMini, isFalse);

    const albumId = 'OLAK5uy_release42';
    final releaseTrack = song.copyWith(
        musicMetadata: const MusicMetadata(
            title: 'Song',
            artist: 'Singer',
            album: 'Release',
            albumPlaylistId: albumId));
    await player.seed(player.state.copyWith(
        videos: [releaseTrack, next], currentlyPlaying: releaseTrack));
    await tester.pumpAndSettle();
    await tester.tap(source);
    await tester.pumpAndSettle();
    expect(find.text('Open playlist'), findsOneWidget);
    expect(find.text('Open album'), findsOneWidget);
    await pressAndroidBack(tester);
    expect(catalog.releases, isEmpty);
    expect(source.hitTestable(), findsOneWidget);
    await tester.tap(source);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open album'));
    await tester.pumpAndSettle();
    expect(catalog.releases, [albumId]);
    final releaseSong = find.text('Release bonus track');
    await tester.scrollUntilVisible(releaseSong, 200,
        scrollable: find.descendant(
            of: find.byType(MusicScreen),
            matching: find.byWidgetPredicate((widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down)));
    expect(releaseSong.hitTestable(), findsOneWidget);
    await pressAndroidBack(tester);
    expect(source.hitTestable(), findsOneWidget);
    expect(player.state.currentlyPlaying, same(releaseTrack));
    expect(player.state.position, const Duration(seconds: 30));
    expect(player.state.playQueue, [next.videoId]);
    expect(player.musicPlayRequests, isEmpty);

    await tester.tap(source);
    await tester.pumpAndSettle();
    await player.seed(player.state.copyWith(currentlyPlaying: next));
    await tester.pumpAndSettle();
    final staleAlbum = find.text('Open album');
    if (staleAlbum.evaluate().isNotEmpty) {
      await tester.tap(staleAlbum);
      await tester.pumpAndSettle();
    }
    expect(catalog.releases, [albumId]);
    expect(find.text('Release bonus track'), findsNothing);
    expect(player.state.currentlyPlaying, same(next));
  });

  testWidgets(
      'Now Playing source keeps a manually queued song album distinct from its public album queue',
      (tester) async {
    const originId = 'OLAK5uy_origin';
    const originTitle = 'Original release';
    const otherId = 'OLAK5uy_other';
    const otherTitle = 'Other release';
    const original = MusicTrack(
        videoId: 'original',
        title: 'Original song',
        albumTitle: originTitle,
        albumPlaylistId: originId);
    const unlinked = MusicTrack(
        videoId: 'unlinked', title: 'Unlinked song', albumTitle: otherTitle);
    const linked = MusicTrack(
        videoId: 'linked',
        title: 'Linked song',
        albumTitle: otherTitle,
        albumPlaylistId: otherId);
    final previousCatalog = musicCatalogService;
    final previousService = service;
    final catalog = _ReleaseCatalog({
      originId: const MusicCollection(
          id: originId, title: originTitle, tracks: [original]),
      otherId: const MusicCollection(
          id: otherId, title: otherTitle, tracks: [unlinked, linked]),
    });
    musicCatalogService = catalog;
    service = _ReleasePlaybackService();
    addTearDown(() {
      musicCatalogService = previousCatalog;
      service = previousService;
    });
    final reference = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: originId,
        displayTitle: originTitle,
        profileId: db.profileId);
    const ready = MediaEvent(state: MediaState.ready);
    await tester.runAsync(() async {
      player.audioSession = await AudioSession.instance;
      player.enqueueZone = Zone.current;
      await player.playPlaylist([original.toVideo()],
          reference: reference, fromMusic: true, audio: true);
      player.setEvent(ready);
    });
    expect(player.state.currentlyPlaying?.videoId, original.videoId);
    await pump(tester, size: const Size(360, 680));
    final source = find.byKey(const ValueKey('music-playing-source'));
    Finder sourceTitle(String title) =>
        find.descendant(of: source, matching: find.text(title));
    expect(sourceTitle(originTitle).hitTestable(), findsOneWidget);
    expect(tester.widget(source), isA<TextButton>());

    unawaited(Navigator.of(tester.element(source)).push<void>(MaterialPageRoute(
        builder: (_) => const MusicScreen(playlistId: otherId))));
    await tester.pumpAndSettle();
    final collectionScroll = find.descendant(
        of: find.byType(MusicScreen),
        matching: find.byWidgetPredicate((widget) =>
            widget is Scrollable &&
            widget.axisDirection == AxisDirection.down));
    for (final (index, track) in [unlinked, linked].indexed) {
      final row = find.byKey(ValueKey('music-song-$index-${track.videoId}'));
      await tester.scrollUntilVisible(row, 150, scrollable: collectionScroll);
      await tester.tap(
          find.descendant(of: row, matching: find.byTooltip('Music actions')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('music-song-add-to-queue')));
      await tester.pumpAndSettle();
    }
    await pressAndroidBack(tester);
    expect(player.playlistReference, reference);
    final appended = player.state.playQueue.toList();
    expect(appended, hasLength(2));

    Future<void> select(String occurrence) async {
      await tester.runAsync(() async {
        await player.selectQueueOccurrence(occurrence);
        player.setEvent(ready);
      });
      await tester.pumpAndSettle();
    }

    await select(appended.first);
    expect(player.state.currentlyPlaying?.videoId, unlinked.videoId);
    expect(
        player.state.currentlyPlaying?.musicMetadata?.albumPlaylistId, isNull);
    expect(sourceTitle(otherTitle), findsNothing,
        reason: 'An unlinked album must never label the queue origin action.');
    expect(find.text(otherTitle).hitTestable(), findsOneWidget);
    expect(sourceTitle(originTitle).hitTestable(), findsOneWidget);
    expect(tester.widget(source), isA<TextButton>());
    final footer = find.byKey(const ValueKey('music-queue-footer'));
    final sleep = find.byKey(const ValueKey('music-player-sleep'));
    final sound = find.byKey(const ValueKey('music-player-sound'));
    expect(find.descendant(of: footer, matching: sleep).hitTestable(),
        findsOneWidget);
    expect(sound.hitTestable(), findsOneWidget);
    expect(tester.getRect(sound).bottom,
        lessThanOrEqualTo(tester.getTopLeft(footer).dy));
    await tester.tap(source);
    await tester.pumpAndSettle();
    expect(catalog.releases, [otherId, originId]);
    expect(find.byType(MusicScreen), findsOneWidget);
    expect(find.text(originTitle), findsOneWidget);
    await pressAndroidBack(tester);
    expect(player.state.currentQueueId, appended.first);

    await select(appended.last);
    expect(player.state.currentlyPlaying?.videoId, linked.videoId);
    expect(sourceTitle(otherTitle).hitTestable(), findsOneWidget);
    await tester.tap(source);
    await tester.pumpAndSettle();
    expect(find.text('Open playlist'), findsOneWidget);
    expect(find.text(originTitle), findsOneWidget);
    await tester.tap(find.text('Open playlist'));
    await tester.pumpAndSettle();
    expect(catalog.releases, [otherId, originId, originId]);
    await pressAndroidBack(tester);

    await tester.tap(source);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open album'));
    await tester.pumpAndSettle();
    expect(catalog.releases, [otherId, originId, originId, otherId]);
    await pressAndroidBack(tester);
    expect(player.state.currentQueueId, appended.last);
    expect(player.playlistReference, reference);
  });

  testWidgets(
      'Now Playing source ignores an unlinked album and a foreign playlist',
      (tester) async {
    player.queueTitle = 'Previous playlist';
    player.sourcePlaylist = const PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: 'PLother',
        profileId: 'other-profile',
        displayTitle: 'Foreign playlist');
    await pump(tester);
    expect(find.byKey(const ValueKey('music-playing-source')), findsNothing);
    expect(find.text('Album'), findsOneWidget);
    expect(player.musicPlayRequests, isEmpty);
  });

  testWidgets(
      'mini player long press opens the authorized device album and returns to the same song',
      (tester) async {
    final tracks = await seedDeviceQueue(tester, albumKey: 'a' * 64);
    await player.seed(player.state.copyWith(isMini: true));
    await pump(tester,
        child: const Align(
            alignment: Alignment.bottomCenter, child: MusicMiniPlayer()));
    final expand = find.byKey(const ValueKey('music-mini-expand'));
    final playing = player.state.offlineCurrentlyPlaying;
    await tester.longPress(expand);
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.text(tracks.last.title), findsOneWidget);
    expect(
        tester
            .widget<ListTile>(find.widgetWithText(ListTile, tracks.first.title))
            .selected,
        isTrue);
    await pressAndroidBack(tester);
    expect(expand.hitTestable(), findsOneWidget);
    expect(player.state.isMini, isTrue);
    expect(player.state.offlineCurrentlyPlaying, same(playing));
    expect(player.state.playQueue, [tracks.last.playbackId]);
    expect(player.localQueueRequests, isEmpty);
  });

  for (final tv in [false, true]) {
    testWidgets(
        'Back from a pending device album song keeps its source and playback on ${tv ? 'TV' : 'phone'}',
        (tester) async {
      final previousTv = app_main.isTv;
      app_main.isTv = tv;
      addTearDown(() => app_main.isTv = previousTv);
      final tracks = await seedDeviceQueue(tester, albumKey: 'a' * 64);
      final playing = player.state.offlineCurrentlyPlaying;
      final startup = Completer<void>();
      player.localQueueStartup = startup.future;
      await pump(tester,
          size: tv ? const Size(960, 640) : const Size(390, 844),
          child: MusicPlayer(television: tv));
      final source = find.byKey(const ValueKey('music-playing-source'));
      await tester.tap(source);
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      final row = find.widgetWithText(ListTile, tracks.last.title);
      final route = ModalRoute.of(tester.element(row));
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pump();
      final opening = find.byType(MusicPlayerOpening);
      expect(
          find.descendant(of: opening, matching: find.text(tracks.last.title)),
          findsOneWidget);
      expect(
          find.descendant(
              of: opening,
              matching:
                  find.byKey(const ValueKey('music-player-loading-ring'))),
          findsOneWidget);
      expect(player.localQueueRequests, hasLength(1));
      expect(startup.isCompleted, isFalse);
      expect(player.state.offlineCurrentlyPlaying, same(playing));

      await pressAndroidBack(tester);
      expect(opening, findsNothing);
      expect(ModalRoute.of(tester.element(row)), same(route));
      expect(route!.isCurrent, isTrue);
      expect(player.musicSelectionFeedback.value, isNull);
      startup.complete();
      await tester.pumpAndSettle();
      expect(row.hitTestable(), findsOneWidget);
      expect(player.state.offlineCurrentlyPlaying, same(playing));
      await pressAndroidBack(tester);
      expect(source.hitTestable(), findsOneWidget);
    });
  }

  testWidgets(
      'music video lookup skips download-only, offline and device songs',
      (tester) async {
    final catalog = await seedVideoSong(tester, downloadOnly: true);
    await pump(tester);
    expect(catalog.requests, isEmpty);
    expect(videoToggle, findsNothing);
    final source = player.state.currentlyPlaying!;
    final saved = DownloadedVideo(
        videoId: source.videoId,
        title: source.title!,
        lengthSeconds: source.lengthSeconds!,
        quality: 'audio',
        musicMetadata: source.musicMetadata,
        audioOnly: true,
        downloadComplete: true);
    final pinned = source.copyWith(
        downloadPlaybackOnly: false,
        explicitMusicDownload: musicDownloadFingerprint(saved));
    await player.seed(player.state
        .copyWith(videos: [pinned, next], currentlyPlaying: pinned));
    await tester.pumpAndSettle();
    expect(catalog.requests, isEmpty);
    expect(videoToggle, findsNothing);
    await player.seed(player.state.copyWith(
        currentlyPlaying: null,
        offlineCurrentlyPlaying: saved,
        videos: [],
        offlineVideos: [saved]));
    await tester.pumpAndSettle();
    expect(catalog.requests, isEmpty);
    expect(videoToggle, findsNothing);
    await seedDeviceQueue(tester);
    await tester.pumpAndSettle();
    expect(catalog.requests, isEmpty);
    expect(videoToggle, findsNothing);
  });

  for (final activeSong in [false, true]) {
    testWidgets(
        'Back to browse during ${activeSong ? "decoder" : "metadata"} preparation still opens the picked recording in mini',
        (tester) async {
      final previousService = service;
      final details = Completer<void>();
      final api = _ReleasePlaybackService(lengthSeconds: 180, details: details);
      service = api;
      addTearDown(() {
        if (!details.isCompleted) details.complete();
        service = previousService;
        api.httpClient.close();
      });
      await tester.runAsync(() async {
        await db.upsertServer(
            const Server(url: 'https://instance.example', inUse: true));
      });
      final queue = TestPlayerCubit(
          PlayerState.init(activeSong ? [song] : null).copyWith(
              currentlyPlaying: activeSong ? song : null,
              isAudio: true,
              isPlaying: activeSong,
              isHidden: !activeSong,
              isMini: true,
              mediaEvent: const MediaEvent(state: MediaState.ready)),
          settings)
        ..audioSession = (_PendingAudioFocus()..activation.complete(true));
      final held = HeldMusicPreparer();
      if (activeSong) queue.manualMusicPreparer = held;
      addTearDown(queue.close);
      final zone = (await tester.runAsync(() async => Zone.current))!;
      late Future<void> selection;
      Widget source(BuildContext page) => Scaffold(
          body: ValueListenableBuilder(
              valueListenable: queue.musicSelectionFeedback,
              builder: (context, pending, _) => Stack(children: [
                    TextButton(
                        child: const Text('Pick next'),
                        onPressed: () {
                          selection = zone.run(() => selectMusicRow(
                              context,
                              queue.musicQueueSelectionOccurrence(next),
                              (current) => queue.playMusicResultSong(next,
                                  isCurrent: current),
                              isCurrent: () => page.mounted));
                        }),
                    if (pending?.showOpeningPlayer == true)
                      activeSong
                          ? MusicPlayerOpening.loading(
                              entry: next,
                              onBack: queue.dismissMusicOpeningPlayer)
                          : Player(844),
                  ])));
      await pump(tester,
          queuePlayer: queue,
          child: Builder(
              builder: (root) => TextButton(
                  child: const Text('Browse results'),
                  onPressed: () {
                    Navigator.of(root)
                        .push<void>(MaterialPageRoute(builder: source));
                  })));
      BackButtonInterceptor.add(queue.handleBackButton,
          name: 'miniPlayer', zIndex: 2, ifNotYetIntercepted: true);
      await tester.tap(find.text('Browse results'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pick next'));
      for (var i = 0; i < 10 && !api.requested.isCompleted; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      expect(api.requested.isCompleted, isTrue);
      if (activeSong) {
        details.complete();
        await tester.runAsync(
            () => held.started.future.timeout(const Duration(seconds: 3)));
      }
      await tester.pump();
      expect(find.byType(MusicPlayerOpening), findsOneWidget);
      await pressAndroidBack(tester);
      expect(find.text('Pick next').hitTestable(), findsOneWidget);
      expect(queue.state.currentlyPlaying?.videoId,
          activeSong ? song.videoId : null);
      await pressAndroidBack(tester);
      expect(find.text('Browse results').hitTestable(), findsOneWidget);
      expect(find.text('Pick next'), findsNothing);
      if (activeSong) {
        expect(held.current[next.videoId]!(), isTrue);
        held.requests[next.videoId]!.complete(true);
      } else {
        details.complete();
      }
      var finished = false;
      unawaited(selection.then((_) => finished = true));
      for (var i = 0; i < 30 && !finished; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(finished, isTrue);
      expect(queue.state.currentQueueId, next.videoId);
      expect(queue.state.isHidden, isFalse);
      expect(queue.state.isMini, isTrue);
      expect(find.text('Browse results').hitTestable(), findsOneWidget);
      expect(queue.musicSelectionFeedback.value, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  const longOpeningTitle = 'Night train across the water and through the city '
      'before the closing reprise';
  for (final queue in [
    [next],
    [
      song,
      next.copyWith(
          musicMetadata: const MusicMetadata(
              title: longOpeningTitle, artist: 'Opening artist')),
    ]
  ]) {
    testWidgets(
        'Back minimizes the selected song from a ${queue.length}-song queue while its source opens',
        (tester) async {
      await player
          .seed(player.state.copyWith(videos: queue, currentlyPlaying: null));
      expect(player.openingSongTitle, isNull);
      final audio = _PendingAudioFocus();
      player.audioSession = audio;
      late Future<void> startup;
      await tester.runAsync(() async {
        startup = player.startSongs(queue, queue.length - 1);
      });
      final long = queue.length > 1;
      await pump(tester,
          size: long ? const Size(320, 568) : const Size(390, 844),
          scale: long ? 2.5 : 1,
          child: Stack(children: [Player(long ? 568 : 844)]));
      final opening = find.byType(MusicPlayerOpening);
      expect(opening, findsOneWidget);
      final title = find.descendant(
          of: opening, matching: find.text(queue.last.musicMetadata!.title));
      expect(title, findsOneWidget);
      expect(
          find.descendant(
              of: opening,
              matching: find.text(queue.last.musicMetadata!.artist)),
          findsOneWidget);
      final cover = find.byKey(const ValueKey('music-player-opening-artwork'));
      final selectedArtwork = find.descendant(
          of: cover, matching: find.byType(MusicPlaybackArtwork));
      expect(
          tester.widget<MusicPlaybackArtwork>(selectedArtwork).video?.videoId,
          queue.last.videoId);
      if (long) {
        final paragraph = tester.renderObject<RenderParagraph>(title);
        expect(paragraph.didExceedMaxLines, isFalse);
        final first = paragraph.getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: 5));
        final last = paragraph.getBoxesForSelection(TextSelection(
            baseOffset: longOpeningTitle.lastIndexOf('reprise'),
            extentOffset: longOpeningTitle.length));
        expect(last.last.top, greaterThan(first.first.top));
        await Scrollable.ensureVisible(tester.element(title), alignment: 1);
        await tester.pump();
        final lastGlyph = paragraph.localToGlobal(last.last.toRect().center);
        expect(tester.getRect(opening).contains(lastGlyph), isTrue);
      }
      expect(find.byKey(const ValueKey('music-player-loading-ring')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('music-player-play')), findsNothing);

      BackButtonInterceptor.add(player.handleBackButton,
          name: 'miniPlayer', zIndex: 2, ifNotYetIntercepted: true);
      await pressAndroidBack(tester);
      expect(player.state.isMini, isTrue);
      expect(player.state.videos.map((v) => v.videoId),
          queue.map((v) => v.videoId));
      expect(find.byType(MusicPlayerOpening), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        audio.activation.completeError(StateError('Audio focus interrupted'));
        await startup;
      });
      expect(player.openingSongTitle, isNull);
    });
  }

  RootStackRouter playingArtistRouter(bool tv, {bool withMini = false}) =>
      RootStackRouter.build(routes: [
        if (tv)
          NamedRouteDef(
              name: 'PlayingRoute',
              path: '/',
              builder: (_, __) =>
                  const Scaffold(body: MusicPlayer(television: true)))
        else
          NamedRouteDef(
              name: MainRoute.name,
              path: '/',
              children: [
                NamedRouteDef(
                    name: 'BrowseRoute',
                    path: '',
                    builder: (_, __) => const Text('Previous page')),
                AutoRoute(page: MusicRoute.page),
              ],
              builder: (context, _) => Scaffold(
                      body: Stack(children: [
                    const AutoRouter(),
                    if (!context.watch<PlayerCubit>().state.isMini)
                      const MusicPlayer()
                    else if (withMini)
                      const Align(
                          alignment: Alignment.bottomCenter,
                          child: MusicMiniPlayer()),
                  ]))),
      ]);

  for (final (tv, useSongActions) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    testWidgets(
        'fullscreen artist opens the selected Music channel (TV: $tv, menu: $useSongActions)',
        (tester) async {
      const id = 'UC0123456789012345678901';
      final catalog = musicCatalogService;
      final previousTv = app_main.isTv;
      final requests = _ArtistCatalog();
      musicCatalogService = requests;
      app_main.isTv = tv;
      addTearDown(() {
        musicCatalogService = catalog;
        app_main.isTv = previousTv;
      });
      final linked = const MusicTrack(videoId: 'song', title: 'Song', artists: [
        'First artist',
        'Featured artist',
        'Guest'
      ], artistLinks: [
        MusicArtist(id: 'UCabcdefghijklmnopqrstuv', name: 'First artist'),
        MusicArtist(id: id, name: 'Featured artist'),
      ]).toVideo();
      await player.seed(player.state
          .copyWith(videos: [linked, next], currentlyPlaying: linked));
      final router = playingArtistRouter(tv);
      addTearDown(router.dispose);
      await pump(tester, child: Router.withConfig(config: router.config()));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextButton, 'First artist'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Guest'), findsOneWidget);
      expect(find.text('Guest'), findsOneWidget);
      if (useSongActions) {
        await openSongActions(tester);
        expect(find.text('Open artist: First artist'), findsOneWidget);
        expect(find.text('Search artist: Guest'), findsOneWidget);
      }
      final link = useSongActions
          ? find.text('Open artist: Featured artist')
          : find.widgetWithText(TextButton, 'Featured artist');
      await tester.ensureVisible(link);
      if (useSongActions) {
        await tapSongAction(tester, link);
      } else {
        await tester.tap(link);
        await tester.pumpAndSettle();
      }
      expect(find.text('Channel $id'), findsOneWidget);
      expect(find.text('Songs'), findsOneWidget);
      expect(find.text('View channel'), findsNothing);
      expect(requests.opened, [id]);
      expect(requests.searches, isEmpty);
      expect(player.state.currentlyPlaying?.videoId, 'song');
      expect(player.state.playQueue, ['next']);
      expect(player.state.position, const Duration(seconds: 30));
      expect(player.state.isMini, !tv);
      expect(player.musicPlayRequests, isEmpty);
      if (tv) {
        await tester.tap(find.byKey(const ValueKey('music-play-artist-songs')));
        await tester.pumpAndSettle();
        expect(player.musicPlayRequests.single.single.videoId, 'next');
        expect(find.byType(MusicPlayer), findsOneWidget);
      } else {
        final pages = router.innerRouterOf<StackRouter>(MainRoute.name)!;
        expect(router.stack, hasLength(1));
        expect(pages.stack.map((page) => page.name),
            ['BrowseRoute', MusicRoute.name]);
        await pages.maybePop();
        await tester.pumpAndSettle();
        expect(find.text('Previous page'), findsOneWidget);
      }
    });
  }

  for (final (tv, useSongActions) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    testWidgets(
        'fullscreen name-only credits open editable Artists (TV: $tv, menu: $useSongActions)',
        (tester) async {
      const flatName =
          'A very long ensemble name, featuring guests & The Strings';
      const secondArtist = 'Guest collaborators';
      final catalog = musicCatalogService;
      final previousTv = app_main.isTv;
      final requests = _ArtistCatalog();
      musicCatalogService = requests;
      app_main.isTv = tv;
      addTearDown(() {
        musicCatalogService = catalog;
        app_main.isTv = previousTv;
      });
      final structured = tv || useSongActions;
      final recording = structured
          ? const MusicTrack(videoId: 'song', title: 'Song', artists: [
              'First artist',
              secondArtist,
            ]).toVideo()
          : song.copyWith(
              musicMetadata:
                  const MusicMetadata(title: 'Song', artist: flatName));
      final expectedQuery = structured ? secondArtist : flatName;
      await player.seed(player.state
          .copyWith(videos: [recording, next], currentlyPlaying: recording));
      final router = playingArtistRouter(tv);
      addTearDown(router.dispose);
      BackButtonInterceptor.add(player.handleBackButton,
          name: 'miniPlayer', zIndex: 2, ifNotYetIntercepted: true);
      await pump(tester,
          size: tv
              ? const Size(960, 640)
              : useSongActions
                  ? const Size(390, 844)
                  : const Size(320, 568),
          scale: structured ? 1 : 2.5,
          child: Router.withConfig(config: router.config()));
      await tester.pumpAndSettle();
      if (structured) {
        expect(find.widgetWithText(TextButton, 'First artist'), findsOneWidget);
      }
      final button = find.widgetWithText(TextButton, expectedQuery);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      expect(button.hitTestable(), findsOneWidget);
      final focus = Focus.of(tester.element(find.text(expectedQuery)));
      if (tv) {
        focus.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else if (useSongActions) {
        await openSongActions(tester);
        await tapSongAction(tester, find.text('Search artist: $expectedQuery'));
      } else {
        await tester.tap(button);
      }
      await tester.pumpAndSettle();

      final input = find.byKey(const ValueKey('music-search'));
      expect(tester.widget<TextField>(input).controller!.text, expectedQuery);
      expect(find.text('Matching artist'), findsOneWidget);
      expect(requests.searches, [expectedQuery]);
      expect(requests.opened, isEmpty);
      expect(player.state.currentlyPlaying, recording);
      expect(player.state.playQueue, ['next']);
      expect(player.state.position, const Duration(seconds: 30));
      expect(player.state.isMini, !tv);
      expect(player.musicPlayRequests, isEmpty);

      if (tv) {
        await pressAndroidBack(tester);
        expect(button, findsOneWidget);
        expect(focus.hasFocus, isTrue);
        expect(player.state.isMini, isFalse);
      } else {
        final pages = router.innerRouterOf<StackRouter>(MainRoute.name)!;
        await pages.maybePop();
        await tester.pumpAndSettle();
        expect(find.text('Previous page'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final (tv, source) in [
    (false, 'linked'),
    (true, 'linked'),
    (false, 'legacy'),
    (false, 'download'),
  ]) {
    testWidgets('Now Playing opens songs for a $source Topic credit (TV: $tv)',
        (tester) async {
      const id = 'UC0123456789012345678901';
      const topic = 'Singer - Topic';
      final catalog = musicCatalogService;
      final previousTv = app_main.isTv;
      final requests = _ArtistCatalog(
          topic: const MusicArtistPage(
              artist: MusicArtist(name: topic, id: id),
              description: 'Auto-generated channel',
              songs: [
            MusicTrack(videoId: 'recording01', title: 'Artist recording')
          ],
              topicRecentUploads: []));
      musicCatalogService = requests;
      app_main.isTv = tv;
      addTearDown(() {
        musicCatalogService = catalog;
        app_main.isTv = previousTv;
      });
      final recording = song.copyWith(
        author: topic,
        authorId: id,
        musicMetadata: source == 'linked'
            ? const MusicMetadata(title: 'Song', artist: topic, artistCredits: [
                MusicArtistCredit(
                    name: topic, id: id, inferredFromUploader: true),
              ])
            : song.musicMetadata,
      );
      if (source == 'download') {
        final offline = DownloadedVideo(
            videoId: song.videoId,
            title: 'Song',
            lengthSeconds: 180,
            quality: 'audio',
            audioOnly: true,
            downloadComplete: true,
            author: topic,
            authorUrl: '/channel/$id',
            musicMetadata: song.musicMetadata);
        await player.seed(player.state.copyWith(
            videos: [],
            currentlyPlaying: null,
            offlineVideos: [offline],
            offlineCurrentlyPlaying: offline));
      } else {
        await player.seed(player.state
            .copyWith(videos: [recording, next], currentlyPlaying: recording));
      }
      final before = player.state;
      final router = playingArtistRouter(tv);
      addTearDown(router.dispose);
      await pump(tester,
          size: tv ? const Size(960, 640) : const Size(390, 844),
          child: Router.withConfig(config: router.config()));
      await tester.pumpAndSettle();
      final button = find.widgetWithText(TextButton, 'Singer');
      expect(button.hitTestable(), findsOneWidget);
      if (tv) {
        Focus.of(tester.element(find.text('Singer'))).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(button);
      }
      await tester.pumpAndSettle();
      expect(requests.opened, [id]);
      expect(requests.searches, isEmpty);
      expect(requests.songSearches, isEmpty);
      expect(find.text('Singer'), findsOneWidget);
      expect(find.text(topic), findsNothing);
      expect(find.text('Auto-generated channel'), findsNothing);
      expect(find.text('View channel'), findsNothing);
      expect(find.text('Artist recording'), findsOneWidget);
      expect(find.byKey(const ValueKey('music-play-artist-songs')),
          findsOneWidget);
      expect(player.state.isMini, !tv);
      expect(player.state.currentQueueId, before.currentQueueId);
      expect(player.state.playQueue, ['next']);
      expect(player.state.position, const Duration(seconds: 30));
      expect(player.musicPlayRequests, isEmpty);
    });
  }

  testWidgets(
      'mini player artist opens Music without expanding or replacing the queue',
      (tester) async {
    const id = 'UC0123456789012345678901';
    final before = musicCatalogService;
    final catalog = _ArtistCatalog();
    musicCatalogService = catalog;
    addTearDown(() => musicCatalogService = before);
    final recording = const MusicTrack(
        videoId: 'song',
        title: 'Song',
        artists: ['Singer - Topic'],
        artistLinks: [MusicArtist(id: id, name: 'Singer - Topic')]).toVideo();
    await player.seed(player.state.copyWith(
        videos: [recording, next], currentlyPlaying: recording, isMini: true));
    final router = playingArtistRouter(false, withMini: true);
    addTearDown(router.dispose);
    await pump(tester, child: Router.withConfig(config: router.config()));
    await tester.pumpAndSettle();
    final mini = find.byKey(const ValueKey('music-mini-expand'));
    await tester.tap(find.descendant(of: mini, matching: find.text('Singer')));
    await tester.pumpAndSettle();
    expect(catalog.opened, [id]);
    expect(find.text('Channel $id'), findsOneWidget);
    expect(find.text('Songs'), findsOneWidget);
    expect(find.text('View channel'), findsNothing);
    expect(player.state.isMini, isTrue);
    expect(player.state.currentlyPlaying, recording);
    expect(player.state.playQueue, ['next']);
    await tester.tap(find.descendant(of: mini, matching: find.text('Song')));
    await tester.pumpAndSettle();
    expect(player.state.isMini, isFalse);
    expect(catalog.opened, [id]);
  });

  for (final (linked, error) in [
    (true, null),
    (false, null),
    (true, TimeoutException('Offline')),
    (false, TimeoutException('Offline')),
    (
      true,
      const MusicArtistChoiceRequired([
        MusicArtistMatch(
            artist: MusicArtist(
                id: 'UCabcdefghijklmnopqrstuv', name: 'Matching artist')),
        MusicArtistMatch(
            artist: MusicArtist(
                id: 'UCzyxwvutsrqponmlkjihgfe', name: 'Matching artist')),
      ])
    ),
  ]) {
    testWidgets(
        'repeat mini artist tap keeps a single Back step (linked: $linked, error: ${error.runtimeType})',
        (tester) async {
      const id = 'UC0123456789012345678901';
      const artist = 'Matching artist';
      final before = musicCatalogService;
      final catalog = _ArtistCatalog(overviewError: error);
      musicCatalogService = catalog;
      addTearDown(() => musicCatalogService = before);
      final recording = song.copyWith(
          musicMetadata: MusicMetadata(
              title: 'Song',
              artist: artist,
              artistCredits: [
            MusicArtistCredit(name: artist, id: linked ? id : null)
          ]));
      await player.seed(player.state.copyWith(
          videos: [recording, next],
          currentlyPlaying: recording,
          isMini: true));
      final router = playingArtistRouter(false, withMini: true);
      addTearDown(router.dispose);
      await pump(tester, child: Router.withConfig(config: router.config()));
      await tester.pumpAndSettle();
      final credit = find.descendant(
          of: find.byKey(const ValueKey('music-mini-expand')),
          matching: find.text(artist));
      await tester.tap(credit);
      await tester.pumpAndSettle();
      expect(catalog.opened, [id]);
      if (error is MusicArtistChoiceRequired) {
        await tester.tap(find.text('Cancel'));
      } else {
        if (error != null) expect(find.text('Retry'), findsOneWidget);
        await tester.tap(credit);
        await tester.pumpAndSettle();
        expect(catalog.opened, [id]);
        await tester.binding.handlePopRoute();
      }
      await tester.pumpAndSettle();
      expect(catalog.searches, linked ? isEmpty : equals([artist]));
      expect(find.text('Previous page'), findsOneWidget);
      expect(player.state.isMini, isTrue);
      expect(player.state.currentlyPlaying, recording);
    });
  }

  testWidgets('mini player artist chooser follows the current queue item',
      (tester) async {
    const lead = MusicArtist(name: 'Lead', id: 'UCabcdefghijklmnopqrstuv');
    const guest = MusicArtist(name: 'Guest', id: 'UC0123456789012345678901');
    final before = musicCatalogService;
    final catalog = _ArtistCatalog();
    musicCatalogService = catalog;
    addTearDown(() => musicCatalogService = before);
    final recording = const MusicTrack(
        videoId: 'duetSong001',
        title: 'Duet',
        artists: ['Lead', 'Guest'],
        artistLinks: [lead, guest]).toVideo();
    await player.seed(player.state.copyWith(
        videos: [recording, next], currentlyPlaying: recording, isMini: true));
    final router = playingArtistRouter(false, withMini: true);
    addTearDown(router.dispose);
    await pump(tester, child: Router.withConfig(config: router.config()));
    await tester.pumpAndSettle();
    Future<void> choose(MusicArtist artist, {bool advance = false}) async {
      await tester.tap(find.byKey(const ValueKey('music-mini-artist')));
      await tester.pumpAndSettle();
      if (advance) {
        await player.seed(player.state.copyWith(currentlyPlaying: next));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.widgetWithText(SimpleDialogOption, artist.name));
      await tester.pumpAndSettle();
    }

    await choose(guest);
    expect(catalog.opened, [guest.id]);
    await choose(lead);
    expect(catalog.opened, [guest.id, lead.id]);
    expect(find.text('Channel ${lead.id}'), findsOneWidget);
    await choose(guest, advance: true);
    expect(catalog.opened, [guest.id, lead.id]);
    expect(player.state.currentlyPlaying, next);
    expect(player.state.isMini, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Channel ${guest.id}'), findsOneWidget);
  });

  for (final mini in [true, false]) {
    testWidgets(
        'player starts with the song and keeps the edition (mini: $mini)',
        (tester) async {
      const raw = 'Lena Shore - Canyon Sky (Lyrics)';
      const artist = 'Lena Shore';
      final recording = song.copyWith(
          author: 'Music publisher',
          title: raw,
          musicMetadata: const MusicMetadata(title: raw, artist: artist));
      await player.seed(player.state.copyWith(
          videos: [recording, next],
          currentlyPlaying: recording,
          isMini: mini));
      await pump(tester,
          child: mini ? const MusicMiniPlayer() : const MusicPlayer());
      await tester.pumpAndSettle();
      expect(find.text('Canyon Sky (Lyrics)'), findsOneWidget);
      expect(find.text(artist), findsOneWidget);
      expect(player.state.currentlyPlaying!.musicMetadata!.title, raw);
      final library = MusicLibraryService.forProfile(db, app.state.profileId);
      await tester
          .runAsync(() => library.save(MusicLibraryEntry.song(recording)));
      const custom = 'Lena Shore - Personal title';
      await tester.runAsync(() => library
          .setSavedSongTitle(recording.videoId, custom, isCurrent: () => true));
      await tester.pumpAndSettle();
      expect(find.text(custom), findsOneWidget);
      expect(find.text('Canyon Sky (Lyrics)'), findsNothing);
    });
  }

  testWidgets('mini player preserves album titles and unrelated prefixes',
      (tester) async {
    for (final metadata in const [
      MusicMetadata(
          title: 'Singer - Intro', artist: 'Singer', isArtTrack: true),
      MusicMetadata(title: 'Another - Intro', artist: 'Singer'),
      MusicMetadata(title: 'Singer - ', artist: 'Singer'),
    ]) {
      final recording = song.copyWith(musicMetadata: metadata);
      await player.seed(player.state.copyWith(
          videos: [recording, next],
          currentlyPlaying: recording,
          isMini: true));
      await pump(tester, child: const MusicMiniPlayer());
      await tester.pumpAndSettle();
      expect(find.text(metadata.title), findsOneWidget);
    }
  });

  testWidgets('a minimized song keeps the clean artist name', (tester) async {
    final recording = song.copyWith(
        musicMetadata:
            const MusicMetadata(title: 'Song', artist: 'Singer - Topic'));
    await player.seed(player.state.copyWith(
        videos: [recording, next], currentlyPlaying: recording, isMini: true));
    await pump(tester, child: const MusicMiniPlayer());
    expect(find.text('Singer'), findsOneWidget);
    expect(find.text('Singer - Topic'), findsNothing);
  });

  testWidgets('an old Topic byline without a channel ID searches Music only',
      (tester) async {
    final catalog = musicCatalogService;
    final requests = _ArtistCatalog();
    musicCatalogService = requests;
    addTearDown(() => musicCatalogService = catalog);
    final recording = song.copyWith(
        musicMetadata:
            const MusicMetadata(title: 'Song', artist: 'Singer - Topic'));
    await player.seed(player.state
        .copyWith(videos: [recording, next], currentlyPlaying: recording));
    final router = playingArtistRouter(false);
    addTearDown(router.dispose);
    await pump(tester, child: Router.withConfig(config: router.config()));
    await tester.pumpAndSettle();
    expect(find.text('Singer - Topic'), findsNothing);
    await tester.tap(find.widgetWithText(TextButton, 'Singer'));
    await tester.pumpAndSettle();
    expect(requests.songSearches, ['Singer']);
    expect(requests.searches, isEmpty);
    expect(requests.opened, isEmpty);
    expect(player.state.currentlyPlaying, recording);
    expect(player.state.playQueue, ['next']);
  });

  testWidgets('device Song actions keep local queue and rename controls',
      (tester) async {
    final tracks = await seedDeviceQueue(tester, allowRename: true);
    await pump(tester, size: const Size(360, 680));
    final library = MusicLibraryService.forProfile(db, db.profileId);
    await revealSongAction(tester, likeButton);
    await chooseAndWait(
        tester, likeButton, () => library.isLiked(tracks.first.playbackId));
    expect(find.byTooltip('Unlike song'), findsOneWidget);
    expect(library.likedSongs.single.id, tracks.first.playbackId);
    expect(
        player.state.offlineCurrentlyPlaying?.videoId, tracks.first.playbackId);
    await revealSongAction(tester, passageShortcut);
    expect(find.byTooltip('Passage bookmarks'), findsOneWidget);
    await revealSongAction(tester, songActionsButton);
    await openSongActions(tester);
    for (final label in ['Play next', 'Add to queue', 'Rename file']) {
      expect(find.text(label), findsOneWidget);
    }
    for (final label in [
      'Play',
      'Preview song',
      'Add to requests',
      'Add to playlist',
      'Download audio',
      'Open artist',
      'Save song',
    ]) {
      expect(find.text(label), findsNothing);
    }
  });

  testWidgets(
      'device songs show local artwork placeholders in expanded and mini playback',
      (tester) async {
    await seedDeviceQueue(tester);
    // The full player mounts its native audio decoder behind the Music UI.
    const audio = MethodChannel('com.ryanheise.just_audio.methods');
    final messenger = tester.binding.defaultBinaryMessenger;
    final channels = [audio];
    messenger.setMockMethodCallHandler(audio, (call) async {
      if (call.method == 'init') {
        final id = call.arguments['id'];
        for (final name in ['methods', 'events', 'data']) {
          final channel = MethodChannel('com.ryanheise.just_audio.$name.$id');
          channels.add(channel);
          messenger.setMockMethodCallHandler(
              channel,
              (request) async =>
                  request.method == 'load' ? {'duration': 180000000} : {});
        }
        return null;
      }
      return {};
    });
    addTearDown(() {
      for (final channel in channels) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    await tester.runAsync(
        () => pump(tester, child: const Stack(children: [Player(844)])));
    final audioBuilder = find.byType(
        BlocBuilder<AudioPlayerCubit, AudioPlayerState>,
        skipOffstage: false);
    final decoder = tester.element(audioBuilder).read<AudioPlayerCubit>();
    try {
      void expectLocalArtwork(String key, IconData icon) {
        final artwork = find.byKey(ValueKey(key));
        expect(find.descendant(of: artwork, matching: find.byIcon(icon)),
            findsOneWidget);
        expect(find.byType(CommunityMusicArtwork, skipOffstage: false),
            findsNothing);
        expect(find.byType(Thumbnail, skipOffstage: false), findsNothing);
      }

      expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('music-player-title')))
              .data,
          'Intro');
      expectLocalArtwork('music-player-artwork', Icons.music_note);
      expect(find.byKey(const ValueKey('music-player-lyrics')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-player-video-toggle')),
          findsNothing);
      expect(find.byKey(const ValueKey('music-player-audio-quality')),
          findsNothing);
      expect(find.byTooltip('Music actions'), findsNothing);
      expect(find.byType(VideoShareButton, skipOffstage: false), findsNothing);
      expect(
          find.byKey(
              ValueKey(('music-player-bookmark', player.state.currentQueueId))),
          findsNothing);
      await player.seed(player.state.copyWith(isMini: true));
      await tester.pump(const Duration(milliseconds: 500));
      // Controls mounted by the layout transition start on the next event turn.
      await tester.pump(Duration.zero);
      expectLocalArtwork('music-mini-artwork', Icons.music_note_rounded);
      expect(
          find.descendant(
              of: find.byKey(const ValueKey('music-mini-player')),
              matching: find.text('Intro')),
          findsOneWidget);
      await tap(tester, 'music-mini-next');
      expect(player.nextCalls, 1);
    } finally {
      await tester.runAsync(() async {
        final closed = decoder.stream.drain<void>();
        await tester.pumpWidget(const SizedBox.shrink());
        await closed.timeout(const Duration(seconds: 2));
      });
    }
  });

  Future<void> changeLyricsTiming(WidgetTester tester, String label) async {
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(TextButton, label));
      // Wait for the settings write started by the tap.
      await (db as SembastSqfDb).db.transaction((_) async {});
    });
    await tester.pumpAndSettle();
  }

  testWidgets('collapsed player reuses the resolved lyric for one occurrence',
      (tester) async {
    const beforeOffset = 'Before the offset';
    const afterOffset = 'After the offset';
    const afterBreak = 'After the break';
    final queue = assignPlaybackQueueIds([song, song]);
    final (first, second) = (queue.first, queue.last);
    await player.seed(player.state.copyWith(
        videos: queue,
        currentlyPlaying: first,
        playQueue: ListQueue.of([playbackQueueId(second)]),
        position: const Duration(milliseconds: 10050)));
    await tester.runAsync(() => setLrclibEnabled(true));
    var requests = 0;
    final expanded = MusicPlayer(lyricsLoader: (_, __, ___) async {
      requests++;
      return const MusicLyrics.synced([
        (start: Duration(seconds: 2), text: beforeOffset),
        (start: Duration(seconds: 10), text: afterOffset),
        (start: Duration(seconds: 17), text: afterBreak),
      ], breakStarts: [
        Duration(seconds: 12)
      ], source: 'LRCLIB');
    });
    await pump(tester,
        child: BlocBuilder<PlayerCubit, PlayerState>(
            builder: (context, state) => state.isMini
                ? const Align(
                    alignment: Alignment.bottomCenter, child: MusicMiniPlayer())
                : expanded));

    expect(settings.state.musicMiniPlayerLyrics, isFalse);
    player.showMiniPlayer();
    await tester.pumpAndSettle();
    expect(find.text('Singer'), findsOneWidget);
    expect(requests, 0);
    await tester.runAsync(() => settings.setMusicMiniPlayerLyrics(true));
    await tester.pumpAndSettle();
    expect(find.text('Singer'), findsOneWidget);
    expect(requests, 0);

    await tap(tester, 'music-mini-expand');
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<ListTile>(find.widgetWithText(ListTile, afterOffset))
            .selected,
        isTrue);
    await tap(tester, 'music-lyrics-timing');
    await changeLyricsTiming(tester, 'Later');
    await pressAndroidBack(tester);
    player.showMiniPlayer();
    await tester.pumpAndSettle();
    expect(find.byType(MusicMiniPlayer), findsOneWidget);
    expect(find.text(beforeOffset), findsOneWidget);
    expect(find.text(afterOffset), findsNothing);
    expect(requests, 1);

    await player.seed(
        player.state.copyWith(position: const Duration(milliseconds: 10100)));
    await tester.pumpAndSettle();
    expect(find.text(afterOffset), findsOneWidget);
    await player.seed(player.state.copyWith(
        position: const Duration(milliseconds: 12100), isPlaying: true));
    await tester.pumpAndSettle();
    await tap(tester, 'music-mini-play');
    expect(player.state.mediaCommand?.type, MediaCommandType.pause);
    await tester.runAsync(() async => player.setEvent(
        const MediaEvent(type: MediaEventType.pause, state: MediaState.pause)));
    await tester.pumpAndSettle();
    expect(player.state.isPlaying, isFalse);
    expect(find.text('Singer'), findsOneWidget);
    expect(find.text(afterOffset), findsNothing);

    await player
        .seed(player.state.copyWith(position: const Duration(seconds: 18)));
    await tester.pumpAndSettle();
    expect(find.text(afterBreak), findsOneWidget);
    player.setEvent(const MediaEvent(
        state: MediaState.error,
        value: PlaybackFailureReason.separateMediaHost));
    await tester.pumpAndSettle();
    final locals =
        AppLocalizations.of(tester.element(find.byType(MusicMiniPlayer)))!;
    expect(find.text(locals.playbackSeparateMediaHost), findsOneWidget);
    expect(find.text(afterBreak), findsNothing);
    player.setEvent(const MediaEvent(state: MediaState.ready));
    await tester.pumpAndSettle();
    expect(find.text(afterBreak), findsOneWidget);

    final audio = _PendingAudioFocus();
    player.audioSession = audio;
    player.transportZone = await tester.runAsync(() async => Zone.current);
    try {
      await tester.fling(find.byKey(const ValueKey('music-mini-expand')),
          const Offset(-50, 0), 1200);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(player.nextCalls, 1);
      expect(
          playbackQueueId(player.openingMusicEntry!), playbackQueueId(second));
      expect(find.text(afterBreak), findsNothing);
      expect(find.text('Singer'), findsOneWidget);
      expect(requests, 1);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        audio.activation.completeError(StateError('Audio focus interrupted'));
        await player.switching;
      });
    }
  });

  testWidgets('device lyrics nudge their original line and word spacing',
      (tester) async {
    final calls = <MethodCall>[];
    final tracks = await seedDeviceQueue(tester, readLyrics: (call) async {
      calls.add(call);
      return {
        'sidecar':
            '[offset:+500]\n[00:00.450]<00:00.450>Sidecar <00:00.530>line',
        'embedded': 'Embedded fallback',
      };
    });
    await tester.runAsync(() => setLrclibEnabled(false));
    player.seekZone = await tester.runAsync(() async => Zone.current);
    final track = tracks.first;
    final occurrence = localMusicPlaybackEntry(track, db.profileId,
        occurrenceId: '${track.playbackId}#second');
    await player.seed(player.state.copyWith(
        offlineCurrentlyPlaying: occurrence,
        offlineVideos: [occurrence, ...player.state.offlineVideos]));
    var providerCalls = 0;
    await pump(tester, child: MusicPlayer(lyricsLoader: (_, __, ___) async {
      providerCalls++;
      return const MusicLyrics.unavailable();
    }));

    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(isLrclibEnabled(), isFalse);
    expect(providerCalls, 0);
    expect(calls.single.arguments, {
      'treeUri':
          'content://com.android.externalstorage.documents/tree/primary%3AMusic',
      'selectionId': null,
      'trackUri': track.uri,
      'trackId': track.playbackId,
    });
    expect(find.text('Lyrics file'), findsOneWidget);
    expect(find.text('Embedded fallback'), findsNothing);
    final row = find.widgetWithText(ListTile, 'Sidecar line');
    await tester.tap(row);
    expect(player.sought, Duration.zero);
    await player.seed(
        player.state.copyWith(position: const Duration(milliseconds: 20)));
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(row).selected, isTrue);

    await tap(tester, 'music-lyrics-timing');
    await changeLyricsTiming(tester, 'Later');
    expect(find.text('+100 ms'), findsOneWidget);
    expect(tester.widget<ListTile>(row).selected, isFalse);
    await tester.tap(row);
    expect(player.sought, const Duration(milliseconds: 50));

    String highlightedWord() {
      final text = tester.widget<Text>(find.text('Sidecar line'));
      final span = text.textSpan! as TextSpan;
      return span.children!
          .cast<TextSpan>()
          .singleWhere(
              (child) => child.style?.decoration == TextDecoration.underline)
          .text!;
    }

    await player.seed(
        player.state.copyWith(position: const Duration(milliseconds: 129)));
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(row).selected, isTrue);
    expect(highlightedWord(), 'Sidecar');
    await player.seed(
        player.state.copyWith(position: const Duration(milliseconds: 130)));
    await tester.pumpAndSettle();
    final line = tester
        .widget<MusicWordTimedLyricLine>(find.byType(MusicWordTimedLyricLine));
    expect(line.words.map((word) => word.start.inMilliseconds), [-50, 30]);
    expect(highlightedWord(), 'line');
    final position = tester
        .widget<Slider>(find.byKey(const ValueKey('music-lyrics-position')));
    expect(position.value, 130);
    await pressAndroidBack(tester);

    await player.seed(player.state.copyWith(
        offlineCurrentlyPlaying: localMusicPlaybackEntry(track, db.profileId)));
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    await tap(tester, 'music-lyrics-timing');
    expect(find.text('+100 ms'), findsOneWidget);
    await pressAndroidBack(tester);
  });

  testWidgets(
      'device lyrics render supplied translations and overlapping voices',
      (tester) async {
    await seedDeviceQueue(tester,
        readLyrics: (_) async => {
              'timedSidecar': [
                {
                  'startMs': 1000,
                  'endMs': 3500,
                  'text': 'Good morning',
                  'language': 'en',
                  'voice': 'Alto',
                  'role': 'lyrics',
                  'translations': [
                    {'language': 'es', 'text': 'Buenos días'},
                  ],
                },
                {
                  'startMs': 2000,
                  'endMs': 4000,
                  'text': 'Rise with me',
                  'language': 'en',
                  'voice': 'Tenor',
                  'role': 'x-bg',
                },
              ],
              'sidecar': 'LRC fallback',
              'embedded': 'Embedded fallback',
            });
    await tester.runAsync(() => setLrclibEnabled(false));
    player.seekZone = await tester.runAsync(() async => Zone.current);
    var providerCalls = 0;
    await pump(tester, child: MusicPlayer(lyricsLoader: (_, __, ___) async {
      providerCalls++;
      return const MusicLyrics.unavailable();
    }));
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(find.text('Lyrics file'), findsOneWidget);
    expect(find.text('LRC fallback'), findsNothing);
    expect(find.text('Embedded fallback'), findsNothing);
    expect(providerCalls, 0);

    final alto = find.widgetWithText(ListTile, 'Good morning');
    final tenor = find.widgetWithText(ListTile, 'Rise with me');
    expect(find.descendant(of: alto, matching: find.text('Alto')), findsOne);
    expect(
        find.descendant(
            of: tenor, matching: find.text('Tenor · Background vocals')),
        findsOne);
    expect(find.descendant(of: alto, matching: find.text('Buenos días')),
        findsOne);
    expect(find.text('Buenos días'), findsOne);
    await tester.tap(tenor);
    expect(player.sought, const Duration(seconds: 2));

    await player.seed(
        player.state.copyWith(position: const Duration(milliseconds: 2500)));
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(alto).selected, isTrue);
    expect(tester.widget<ListTile>(tenor).selected, isTrue);
    await player.seed(
        player.state.copyWith(position: const Duration(milliseconds: 3500)));
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(alto).selected, isFalse);
    expect(tester.widget<ListTile>(tenor).selected, isTrue);
    await pressAndroidBack(tester);
  });

  testWidgets('device lyrics keep both supplied lines of a SubRip cue',
      (tester) async {
    await seedDeviceQueue(tester,
        readLyrics: (_) async => {
              'timedSidecar': [
                {
                  'startMs': 1250,
                  'endMs': 3000,
                  'text': '- Good night\n- Bonne nuit',
                },
              ],
            });
    player.seekZone = await tester.runAsync(() async => Zone.current);
    await pump(tester);
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    final row = find.widgetWithText(ListTile, '- Good night\n- Bonne nuit');
    expect(row, findsOneWidget);
    await tester.tap(row);
    expect(player.sought, const Duration(milliseconds: 1250));
    await pressAndroidBack(tester);
  });

  testWidgets('device lyrics fall back to embedded and reload a missing file',
      (tester) async {
    var reads = 0;
    await seedDeviceQueue(tester, readLyrics: (call) async {
      if (++reads > 1) return null;
      return {'sidecar': '[ti:Metadata only]', 'embedded': 'Embedded line'};
    });
    var providerCalls = 0;
    await pump(tester, child: MusicPlayer(lyricsLoader: (_, __, ___) async {
      providerCalls++;
      return const MusicLyrics.unavailable();
    }));
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(find.text('Embedded lyrics'), findsOneWidget);
    expect(find.text('Embedded line'), findsOneWidget);
    await pressAndroidBack(tester);

    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(find.text('No lyrics available for this track'), findsOneWidget);
    expect(find.text('Embedded line'), findsNothing);
    expect(providerCalls, 0);
    expect(reads, 2);
    await pressAndroidBack(tester);
  });

  testWidgets(
      'device lyrics open the editor for a readable song without lyrics',
      (tester) async {
    var reads = 0;
    final tracks = await seedDeviceQueue(tester, readLyrics: (_) async {
      reads++;
      return <String, String>{};
    });
    await pump(tester);
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(find.text('No lyrics available for this track'), findsOneWidget);
    await tap(tester, 'music-lyrics-edit-timed');
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(find.text('Edit timed lyrics'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    await pressAndroidBack(tester);
    expect(find.byKey(const ValueKey('music-lyrics-reader')), findsOneWidget);

    await tap(tester, 'music-lyrics-edit-plain');
    await tester.pumpAndSettle();
    expect(find.text('Edit plain lyrics'), findsOneWidget);
    expect(find.text('Set line time'), findsNothing);
    const plain = 'My authored line';
    final authoring = LocalMusicLyricsAuthoring.forTrack(
      database: db,
      track: tracks.first,
      isCurrent: () => true,
    )!;
    await tester.enterText(find.byType(TextField), plain);
    await chooseAndWait(
      tester,
      find.text('Save'),
      () => authoring.readPlainDraft() == plain,
    );
    expect(find.text('My plain lyrics'), findsOneWidget);
    expect(find.text(plain), findsOneWidget);
    await pressAndroidBack(tester);
  });

  testWidgets('device lyrics discard a pending file read after skipping',
      (tester) async {
    final pending = Completer<Object?>();
    String? openingUri;
    await seedDeviceQueue(tester, readLyrics: (call) async {
      final uri = call.arguments['trackUri'] as String;
      openingUri ??= uri;
      if (uri == openingUri) return pending.future;
      return {'embedded': 'Next file lyrics'};
    });
    await pump(tester);
    await tap(tester, 'music-player-lyrics');
    await tester.pump(const Duration(milliseconds: 500));
    await player.seed(player.state
        .copyWith(offlineCurrentlyPlaying: player.state.offlineVideos.last));
    pending.complete({'sidecar': 'Previous track lyrics'});
    await tester.pumpAndSettle();
    expect(find.text('Previous track lyrics'), findsNothing);
    expect(find.text('Next file lyrics'), findsOneWidget);
    await pressAndroidBack(tester);
  });

  testWidgets(
      'device scrub follows reader text settings at short cue boundaries',
      (tester) async {
    const embedded = '[00:01.080]Later\n'
        '[00:01.020]  北窗  \nContinuation\n'
        '[00:01.020]Second voice\n[00:01.040]';
    await seedDeviceQueue(tester,
        readLyrics: (_) async => {'embedded': embedded});
    player.seekZone = await tester.runAsync(() async => Zone.current);
    await tester.runAsync(() =>
        const MusicLyricsReaderPreferences(multiline: false, trim: true)
            .save(db));
    await pump(tester, size: const Size(320, 568), scale: 2);
    final progress = find.byKey(const ValueKey('music-player-progress'));
    await tester.ensureVisible(progress);
    final slider = tester.widget<Slider>(progress);
    final cue = find.byKey(const ValueKey('music-player-scrub-lyric'));
    Future<void> check(int ms, String? expected) async {
      slider.onChanged!(ms.toDouble());
      await tester.pumpAndSettle();
      if (expected == null) {
        expect(cue, findsNothing);
      } else {
        expect(tester.widget<Text>(cue).data, expected);
      }
    }

    await check(1019, null);
    await check(1020, '北窗');
    await check(1039, '北窗');
    await check(1040, null);
    await check(1079, null);
    await check(1080, 'Later');
    expect(player.sought, isNull);
    slider.onChangeEnd!(1080);
    await tester.pump(const Duration(milliseconds: 1300));
    await tester.pumpAndSettle();

    await player.seed(
        player.state.copyWith(position: const Duration(milliseconds: 1020)));
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, '北窗'), findsOneWidget);
    final readerSlider = find.byKey(const ValueKey('music-lyrics-position'));
    expect(tester.getSize(readerSlider).width, greaterThan(160));
    expect(find.widgetWithText(FilterChip, 'Follow lyrics').hitTestable(),
        findsOneWidget);
    await pressAndroidBack(tester);
    await tester.runAsync(() => const MusicLyricsReaderPreferences().save(db));
    tester
        .widget<Slider>(find.byKey(const ValueKey('music-player-progress')))
        .onChanged!(1020);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(cue).data, '  北窗  \nContinuation');
  });

  testWidgets('device seek lyrics read once per scrub and retire late results',
      (tester) async {
    var reads = 0;
    final pending = Completer<Object?>();
    await seedDeviceQueue(tester, readLyrics: (_) async {
      if (++reads == 2) return pending.future;
      return {
        'timedSidecar': [
          {'startMs': 1000, 'endMs': 2250, 'text': 'Amber 北'},
          {'startMs': 5000, 'endMs': 6500, 'text': 'Moss'},
        ]
      };
    });
    await tester.runAsync(player.prepareMusicSeekLyrics);
    for (final milliseconds in [1000, 1250, 2249]) {
      expect(
          player.musicLyricAt(Duration(milliseconds: milliseconds)), 'Amber 北');
    }
    expect(player.musicLyricAt(const Duration(milliseconds: 2250)), isNull);
    expect(player.musicLyricAt(const Duration(milliseconds: 5100)), 'Moss');
    expect(reads, 1);

    final staleRead = player.prepareMusicSeekLyrics();
    await tester.pump();
    expect(reads, 2);
    await player.seed(player.state
        .copyWith(offlineCurrentlyPlaying: player.state.offlineVideos.last));
    pending.complete({'sidecar': '[00:01]Retired'});
    await staleRead;
    expect(player.musicLyricAt(const Duration(milliseconds: 1500)), isNull);
    await tester.runAsync(player.prepareMusicSeekLyrics);
    expect(player.musicLyricAt(const Duration(milliseconds: 1500)), 'Amber 北');
    await tester.runAsync(LocalMusicLibrary.instance.disable);
    expect(player.musicLyricAt(const Duration(milliseconds: 1500)), isNull);
  });

  testWidgets(
      'device queue plays the selected local track and retains speed and pitch',
      (tester) async {
    const art =
        '/data/user/0/com.github.dvbeckwitt.videre/cache/local-music/cover.png';
    final tracks = await seedDeviceQueue(tester, embeddedArt: art);
    await pump(tester);
    await tap(tester, 'music-player-sound');
    await tester.pumpAndSettle();
    await tap(tester, 'playback-speed-increase');
    await tap(tester, 'playback-pitch-increase');
    expect(player.state.speed, 1.05);
    expect(player.state.pitchSemitones, 1);
    Navigator.of(tester
            .element(find.byKey(const ValueKey('playback-pitch-increase'))))
        .pop();
    await tester.pumpAndSettle();

    await tap(tester, 'music-player-queue');
    final second = tracks.last;
    final row = find.byKey(ValueKey('music-queue-${second.playbackId}'));
    expect(find.descendant(of: row, matching: find.text(second.title)),
        findsOneWidget);
    final embeddedImage = find.image(FileImage(File(art)));
    expect(find.descendant(of: row, matching: embeddedImage), findsOneWidget);
    expect(find.byType(CommunityMusicArtwork), findsNothing);
    await startQueueSelection(tester, row);
    await tester.pump();
    await tap(tester, 'music-queue-selection-menu');
    await tester.pumpAndSettle();
    expect(find.text('Save to playlist'), findsNothing);
    expect(find.text('Download audio'), findsNothing);
    expect(find.text('Play next'), findsOneWidget);
    await tester.tap(find.text('Play'));
    await tester.pumpAndSettle();
    expect(player.localQueueRequests.single.single, same(second));
    expect(player.state.videos, isEmpty);
    final entry = player.state.offlineVideos.last;
    await pump(tester,
        child:
            MusicPlaybackArtwork(music: entry.musicMetadata, offline: entry));
    expect(embeddedImage, findsOneWidget);
    await tester.runAsync(LocalMusicLibrary.instance.disable);
    await tester.pump();
    expect(embeddedImage, findsNothing);
    expect(find.byIcon(Icons.music_note), findsOneWidget);
    expect(find.byType(CommunityMusicArtwork), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Lyrics asks before contacting LRCLIB and follows the active song',
      (tester) async {
    final calls = <(String, String, int?, String)>[];
    await pump(tester,
        child: MusicPlayer(lyricsLoader: (track, duration, id) async {
      calls.add((track.title, track.artist, duration, id));
      if (id == next.videoId) return const MusicLyrics.plain('Next refrain');
      return const MusicLyrics.synced([
        (start: Duration(seconds: 30), text: 'Fixture refrain'),
        (start: Duration(seconds: 33), text: 'Fixture refrain'),
      ], source: 'LRCLIB');
    }));
    expect(isLrclibEnabled(), isFalse);
    expect(calls, isEmpty);
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(calls, isEmpty);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(isLrclibEnabled(), isFalse);
    expect(calls, isEmpty);

    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
    await tester.pumpAndSettle();
    expect(isLrclibEnabled(), isTrue);
    final reader = find.byKey(const ValueKey('music-lyrics-reader'));
    expect(tester.getSize(reader), tester.view.physicalSize);
    expect(find.byType(BottomSheet), findsNothing);
    expect(calls, [
      (
        song.musicMetadata!.title,
        song.musicMetadata!.artist,
        song.lengthSeconds,
        song.videoId
      )
    ]);
    expect(find.text('LRCLIB'), findsOneWidget);
    final lines = find.widgetWithText(ListTile, 'Fixture refrain');
    expect(lines, findsNWidgets(2));
    expect(tester.widget<ListTile>(lines.first).selected, isTrue);
    expect(tester.widget<ListTile>(lines.last).selected, isFalse);
    await tester.tap(lines.last);
    expect(player.sought, const Duration(seconds: 33));
    final previousLineTap = tester.widget<ListTile>(lines.first).onTap!;
    player.previewMusicEntry = next;
    previousLineTap();
    expect(player.sought, const Duration(seconds: 33));
    player.previewMusicEntry = null;
    await player.seed(player.state.copyWith(currentlyPlaying: next));
    await tester.pumpAndSettle();
    expect(lines, findsNothing);
    expect(find.text('Next refrain'), findsOneWidget);
    expect(calls.map((request) => request.$4), [song.videoId, next.videoId]);
    await pressAndroidBack(tester);
    expect(player.state.currentlyPlaying?.videoId, next.videoId);
  });

  testWidgets('lyric sharing uses the cover of the credited performance',
      (tester) async {
    final original =
        song.copyWith(videoId: 'coverStudio', queueEntryId: 'saved-row');
    final performance = next.copyWith(videoId: 'coverLive01');
    final directory =
        Directory.systemTemp.createTempSync('videre-share-covers-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => directory.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await directory.delete(recursive: true);
    });
    final cache = MusicCommunityCoverCache(
      loader: (track, _, {required isCurrent}) async {
        final recorder = PictureRecorder();
        Canvas(recorder).drawColor(
            track == original.musicMetadata ? Colors.red : Colors.blue,
            BlendMode.src);
        final picture = recorder.endRecording();
        final image = await picture.toImage(1, 1);
        final png = await image.toByteData(format: ImageByteFormat.png);
        image.dispose();
        picture.dispose();
        return png!.buffer.asUint8List();
      },
    );
    final files = <String, String>{};
    await tester.runAsync(() async {
      await setCommunityCoverArtEnabled(true);
      await setLrclibEnabled(true);
      for (final recording in [original, performance]) {
        final file = await cache.load(db.profileId, recording.videoId,
            recording.musicMetadata!, recording.lengthSeconds,
            isCurrent: () => true);
        files[recording.videoId] = file!.path;
      }
    });
    Future<void> play({required bool sameRecording}) =>
        player.seed(player.state.copyWith(
            currentlyPlaying:
                MusicAlternateUpload(performance, sameRecording: sameRecording)
                    .playbackFor(original)));
    await play(sameRecording: false);
    await pump(tester,
        child: MusicLyricsButton(
            loader: (_, __, ___) async => const MusicLyrics.synced(
                [(start: Duration.zero, text: 'Silver tile')])));
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    MusicLyricsReader reader() => tester.widget(find.byType(MusicLyricsReader));
    final live = reader();
    expect(live.recordingId, performance.videoId);
    expect(live.track, performance.musicMetadata);
    expect((await tester.runAsync(live.loadShareArtwork!))!.single.path,
        files[performance.videoId]);
    expect(player.state.currentQueueId, original.queueEntryId);

    await play(sameRecording: true);
    await tester.pumpAndSettle();
    expect(await tester.runAsync(live.loadShareArtwork!), isEmpty);
    final studio = reader();
    expect(studio.recordingId, original.videoId);
    expect((await tester.runAsync(studio.loadShareArtwork!))!.single.path,
        files[original.videoId]);
    await tester.runAsync(() => setCommunityCoverArtEnabled(false));
    expect(await tester.runAsync(studio.loadShareArtwork!), isEmpty);
  });

  testWidgets('Timed lyric sharing requires permission for each export', (
    tester,
  ) async {
    const videoId = 'lyricshare1';
    await player.seed(player.state
        .copyWith(currentlyPlaying: song.copyWith(videoId: videoId)));
    await tester.runAsync(() async {
      await setLrclibEnabled(true);
      await MusicLyricsCorrections(db.forProfile(db.profileId)).save(
        videoId,
        const MusicLyricsCorrection(
          MusicLyrics.synced([
            (start: Duration(seconds: 30), text: 'The first selected line'),
            (start: Duration(seconds: 31), text: 'A line to leave out'),
            (start: Duration(seconds: 31), text: 'The second selected line'),
          ], source: 'LRCLIB'),
          edited: true,
        ),
      );
    });
    const channel = MethodChannel('dev.fluttercommunity.plus/share');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final shares = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      shares.add(call);
      return 'fixture-receiver';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await pump(
      tester,
      child: MusicPlayer(
        lyricsLoader: (_, __, ___) async => const MusicLyrics.unavailable(),
      ),
    );
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();

    await tester.tap(find.text('Select lines'));
    await tester.pumpAndSettle();
    final shareLines = find.byKey(const ValueKey('music-lyrics-share'));
    final shareText = find.widgetWithText(FilledButton, 'Share text');
    final shareImage = find.widgetWithText(FilledButton, 'Share image');
    final permission = find.widgetWithText(
      CheckboxListTile,
      'I have permission to share these lyrics',
    );
    expect(tester.widget<FilledButton>(shareLines).onPressed, isNull);

    final first = find.widgetWithText(ListTile, 'The first selected line');
    final second = find.widgetWithText(ListTile, 'The second selected line');
    await tester.tap(second);
    await tester.tap(first);
    await tester.pumpAndSettle();
    expect(player.sought, isNull);
    expect(tester.widget<ListTile>(first).selected, isTrue);
    expect(tester.widget<ListTile>(second).selected, isTrue);

    await tester.tap(shareLines);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(shareText).onPressed, isNull);
    expect(tester.widget<FilledButton>(shareImage).onPressed, isNull);
    await pressAndroidBack(tester);
    expect(shares, isEmpty);
    expect(tester.widget<ListTile>(second).selected, isTrue);

    await tester.tap(shareLines);
    await tester.pumpAndSettle();
    await tester.tap(permission);
    await tester.pumpAndSettle();
    await tester.tap(shareText);
    await tester.pumpAndSettle();
    expect(shares.single.method, 'share');
    expect(
      shares.single.arguments['text'],
      'The first selected line\nThe second selected line\n\n'
      '${song.musicMetadata!.title}\n${song.musicMetadata!.artist}\n'
      'Lyrics source: LRCLIB\nUser-edited lyrics',
    );

    await tester.tap(shareLines);
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(permission).value, isFalse);
    await tester.tap(permission);
    await tester.pumpAndSettle();
    await tester.runAsync(() => setLrclibEnabled(false));
    await tester.pumpAndSettle();
    await tester.tap(shareText);
    await tester.pumpAndSettle();
    expect(shares, hasLength(1));
    expect(find.text('Edited on this device'), findsOneWidget);
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    expect(permission, findsNothing);
  });

  testWidgets('Approved lyrics reopen from the same download with LRCLIB off',
      (tester) async {
    Future<void> tapAndWaitForLyricsWrite(Finder button) async {
      await tester.runAsync(() async {
        final updates = StreamIterator<void>(MusicOfflineLyrics(db).changes);
        try {
          expect(await updates.moveNext(), isTrue);
          await tester.tap(button);
          expect(await updates.moveNext().timeout(const Duration(seconds: 2)),
              isTrue);
        } finally {
          await updates.cancel();
        }
      });
      await tester.pump();
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
    }

    await tester.runAsync(() => setLrclibEnabled(true));
    var lookups = 0;
    await pump(tester, child: MusicPlayer(lyricsLoader: (_, __, ___) async {
      lookups++;
      return const MusicLyrics.plain('Saved verse', source: 'LRCLIB');
    }));
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    final save = find.text('Save lyrics offline');
    await tapAndWaitForLyricsWrite(save);
    final remove = find.text('Remove offline lyrics');
    expect(remove, findsOneWidget);
    await pressAndroidBack(tester);
    await tester.runAsync(() => setLrclibEnabled(false));
    await player.seed(player.state.copyWith(
        currentlyPlaying: null,
        offlineCurrentlyPlaying: DownloadedVideo(
            videoId: song.videoId,
            title: song.title ?? 'Song',
            author: song.author,
            lengthSeconds: song.lengthSeconds ?? 180,
            quality: 'Audio',
            musicMetadata: song.musicMetadata)));
    await tester.pumpAndSettle();
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Saved verse'), findsOneWidget);
    expect(find.text('LRCLIB'), findsOneWidget);
    expect(lookups, 1);
    await tapAndWaitForLyricsWrite(remove);
    expect(find.text('Saved verse'), findsNothing);
    expect(find.text('No lyrics available for this track'), findsOneWidget);
    expect(lookups, 1);
    await pressAndroidBack(tester);
  });

  testWidgets('a physically edited download shows original lyrics as text',
      (tester) async {
    await tester.runAsync(() => setLrclibEnabled(true));
    await pump(tester,
        child: MusicPlayer(lyricsLoader: (_, duration, __) async {
      expect(duration, isNull);
      return const MusicLyrics.synced([
        (start: Duration(seconds: 2), text: 'Original timed line'),
      ]);
    }));
    await player.seed(player.state.copyWith(
        currentlyPlaying: null,
        offlineCurrentlyPlaying: DownloadedVideo(
            videoId: song.videoId,
            title: 'Song',
            quality: 'Audio',
            audioOnly: true,
            sponsorEditSignature: 'cut',
            lengthSeconds: 45,
            musicMetadata: song.musicMetadata)));
    await tester.pumpAndSettle();
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(find.text('Original timed line'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Original timed line'), findsNothing);
    expect(player.currentMusicLyric.value, isNull);
  });

  testWidgets('Inline lyrics follow the song and keep transport in reach',
      (tester) async {
    const ready = MediaEvent(state: MediaState.ready);
    const firstLine = 'First timed line';
    const secondLine = 'Second timed line';
    const thirdLine = 'Another song’s timed line';
    final third = next.copyWith(
        videoId: 'third',
        title: 'Third',
        musicMetadata: const MusicMetadata(title: 'Third', artist: 'Singer'));
    final previousService = service;
    service = _ReleasePlaybackService(lengthSeconds: 180);
    addTearDown(() => service = previousService);
    await tester.runAsync(() async {
      await setLrclibEnabled(true);
      await MusicLyricsTimingPreference(db, song.videoId).save(100);
      player.audioSession = await AudioSession.instance;
      player.transportZone = Zone.current;
    });
    await player.seed(player.state.copyWith(
        videos: [song, next, third],
        playQueue: ListQueue.of([next.videoId, third.videoId])));
    await pump(tester, child: MusicPlayer(lyricsLoader: (_, __, id) async {
      if (id == next.videoId) return const MusicLyrics.unavailable();
      if (id == third.videoId) {
        return const MusicLyrics.synced([
          (start: Duration.zero, text: thirdLine),
        ]);
      }
      return const MusicLyrics.synced([
        (start: Duration(seconds: 29), text: firstLine),
        (start: Duration(seconds: 30), text: secondLine),
      ]);
    }));

    final artwork = find.byKey(const ValueKey('music-player-artwork'));
    final inline =
        find.byKey(const ValueKey('music-player-inline-lyrics-pane'));
    Finder line(String text) => find.descendant(
        of: inline, matching: find.widgetWithText(ListTile, text));
    bool selected(String text) => tester.widget<ListTile>(line(text)).selected;
    await tap(tester, 'music-player-inline-lyrics');
    await tester.pumpAndSettle();
    expect(inline, findsOneWidget);
    expect(artwork.hitTestable(), findsNothing);
    expect(selected(firstLine), isTrue);
    await player.seed(
        player.state.copyWith(position: const Duration(milliseconds: 30100)));
    await tester.pumpAndSettle();
    expect(selected(secondLine), isTrue);

    Future<void> pressTransport(String key) async {
      final button = find.byKey(ValueKey(key));
      expect(button.hitTestable(), findsOneWidget);
      await tester.runAsync(() => tester.tap(button));
      await tester.pump();
    }

    expect(find.byKey(const ValueKey('music-player-previous')).hitTestable(),
        findsOneWidget);
    await pressTransport('music-player-play');
    expect(player.state.mediaCommand?.type, MediaCommandType.play);
    await tester.runAsync(() async => player.setEvent(const MediaEvent(
        type: MediaEventType.play, state: MediaState.playing)));
    await tester.pumpAndSettle();
    await pressTransport('music-player-play');
    expect(player.state.mediaCommand?.type, MediaCommandType.pause);
    await tester.runAsync(() async => player.setEvent(
        const MediaEvent(type: MediaEventType.pause, state: MediaState.pause)));
    await tester.pumpAndSettle();

    Future<void> skipTo(Video track) async {
      await pressTransport('music-player-next');
      await tester.runAsync(() async {
        if (player.state.currentlyPlaying?.videoId != track.videoId) {
          await player.stream
              .firstWhere((s) => s.currentlyPlaying?.videoId == track.videoId)
              .timeout(const Duration(seconds: 5));
        }
        player.setEvent(ready);
      });
      await tester.pumpAndSettle();
      expect(player.state.currentlyPlaying?.videoId, track.videoId);
      expect(inline, findsOneWidget);
    }

    await skipTo(next);
    expect(find.text('No lyrics available for this track'), findsOneWidget);
    expect(find.text(firstLine), findsNothing);
    expect(find.text(secondLine), findsNothing);
    await skipTo(third);
    expect(selected(thirdLine), isTrue);
    expect(player.nextCalls, 2);

    await tap(tester, 'music-player-inline-lyrics-close');
    await tester.pumpAndSettle();
    expect(inline, findsNothing);
    expect(artwork.hitTestable(), findsOneWidget);
    expect(find.byKey(const ValueKey('music-player-lyrics')).hitTestable(),
        findsOneWidget);
  });

  testWidgets('Lyrics skips a missing song and ignores a retired response',
      (tester) async {
    await tester.runAsync(() => setLrclibEnabled(true));
    final oldResult = Completer<MusicLyrics>();
    final calls = <String>[];
    final third = next.copyWith(
        videoId: 'third',
        title: 'Third',
        musicMetadata: const MusicMetadata(title: 'Third', artist: 'Singer'));
    await pump(tester, child: MusicPlayer(lyricsLoader: (_, __, id) async {
      calls.add(id);
      if (id == song.videoId) return oldResult.future;
      if (id == next.videoId) return const MusicLyrics.unavailable();
      return const MusicLyrics.plain('Third verse');
    }));
    await tap(tester, 'music-player-lyrics');
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, [song.videoId]);
    await player.seed(player.state.copyWith(currentlyPlaying: next));
    await tester.pumpAndSettle();
    expect(find.text('No lyrics available for this track'), findsOneWidget);
    await player.seed(player.state.copyWith(currentlyPlaying: third));
    await tester.pumpAndSettle();
    expect(find.text('Third verse'), findsOneWidget);
    oldResult.complete(const MusicLyrics.plain('Retired verse'));
    await tester.pumpAndSettle();
    expect(find.text('Retired verse'), findsNothing);
    expect(find.text('Third verse'), findsOneWidget);
    expect(calls, [song.videoId, next.videoId, third.videoId]);
    final other = await tester.runAsync(() => db.createProfile('Other'));
    await tester.runAsync(() => db.useProfile(other!.id));
    app.profileChanged(other!.id);
    await tester.pumpAndSettle();
    expect(find.text('Third verse'), findsNothing);
    expect(find.text('No lyrics available for this track'), findsOneWidget);
    expect(calls, hasLength(3));
    await pressAndroidBack(tester);
  });

  for (final disableAnimations in [false, true]) {
    testWidgets(
        'Synced lyrics follow playback and yield to scrolling (motion off: $disableAnimations)',
        (tester) async {
      await tester.runAsync(() => setLrclibEnabled(true));
      final cues = [
        for (var i = 0; i < 80; i++)
          (start: Duration(seconds: i * 2), text: 'Lyric line $i'),
      ];
      await pump(tester,
          disableAnimations: disableAnimations,
          child: MusicPlayer(
              lyricsLoader: (_, __, ___) async => MusicLyrics.synced(cues)));
      await tap(tester, 'music-player-lyrics');
      await tester.pumpAndSettle();

      Finder line(int index) =>
          find.widgetWithText(ListTile, 'Lyric line $index');
      final viewport = find.descendant(
          of: find.byKey(const ValueKey('music-lyrics-lines')),
          matching: find.byType(Scrollable));
      final follow = find.widgetWithText(FilterChip, 'Follow lyrics');
      bool following() => tester.widget<FilterChip>(follow).selected;
      expect(line(15).hitTestable(), findsOneWidget);
      final selected = tester.widget<ListTile>(line(15));
      expect(selected.selected, isTrue);
      expect(selected.titleTextStyle?.fontWeight, FontWeight.w700);
      expect(
          tester
              .widget<AnimatedContainer>(find.descendant(
                  of: line(15), matching: find.byType(AnimatedContainer)))
              .duration,
          disableAnimations
              ? Duration.zero
              : const Duration(milliseconds: 180));
      expect(following(), isTrue);

      await player.seed(player.state.copyWith(position: cues[16].start));
      await tester.pumpAndSettle();
      expect(tester.widget<ListTile>(line(16)).selected, isTrue);
      expect(line(16).hitTestable(), findsOneWidget);
      expect(following(), isTrue);

      final rowFocus = Focus.of(tester.element(find.text('Lyric line 16')));
      rowFocus.requestFocus();
      await tester.pumpAndSettle();
      expect(following(), isFalse);
      final followFocus = Focus.of(tester.element(find.text('Follow lyrics')));
      followFocus.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(following(), isTrue);
      expect(followFocus.hasPrimaryFocus, isTrue);

      await tester.drag(viewport, const Offset(0, 240));
      await tester.pumpAndSettle();
      expect(following(), isFalse);
      final pausedPosition = tester.state<ScrollableState>(viewport).position;
      final pausedOffset = pausedPosition.pixels;
      await player.seed(player.state.copyWith(position: cues[70].start));
      await tester.pumpAndSettle();
      expect(line(70).hitTestable(), findsNothing);
      expect(pausedPosition.pixels, pausedOffset);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(following(), isTrue);
      expect(line(70).hitTestable(), findsOneWidget);
      expect(tester.widget<ListTile>(line(70)).selected, isTrue);

      await tester.tap(follow);
      await tester.pump(const Duration(seconds: 6));
      expect(following(), isFalse);
      await tester.tap(follow);
      await tester.pumpAndSettle();
      expect(following(), isTrue);
      expect(line(70).hitTestable(), findsOneWidget);
      expect(tester.widget<ListTile>(line(70)).selected, isTrue);

      await player.seed(player.state.copyWith(position: Duration.zero));
      await tester.pumpAndSettle();
      expect(line(0).hitTestable(), findsOneWidget);
      expect(tester.widget<ListTile>(line(0)).selected, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Lyrics keeps the remote step and highlighted row together',
      (tester) async {
    await tester.runAsync(() => setLrclibEnabled(true));
    await pump(tester,
        child: MusicPlayer(
            lyricsLoader: (_, __, ___) async => const MusicLyrics.synced([
                  (start: Duration.zero, text: 'First row'),
                  (start: Duration(seconds: 31), text: 'Second row'),
                ])));
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    final progress = find.byKey(const ValueKey('music-lyrics-position'));
    final focus = Focus.of(tester.element(find
        .descendant(
            of: progress, matching: find.byType(CompositedTransformTarget))
        .last));
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    final preview = find.byKey(const ValueKey('music-lyrics-seek-preview'));
    expect(player.sought, greaterThan(const Duration(seconds: 30)));
    expect(tester.widget<Text>(preview).data, contains('Second row'));
    expect(tester.widget<Slider>(progress).value,
        player.sought!.inMilliseconds.toDouble());
    expect(
        tester
            .widget<ListTile>(find.widgetWithText(ListTile, 'Second row'))
            .selected,
        isTrue);
    await tester.pump(const Duration(milliseconds: 1300));
    expect(preview, findsNothing);
    final node = tester.semantics.find(progress);
    tester.semantics
        .decrease(find.semantics.byPredicate((item) => item.id == node.id));
    await tester.pump();
    expect(tester.widget<Text>(preview).data, contains('First row'));
    expect(tester.widget<Slider>(progress).value,
        player.sought!.inMilliseconds.toDouble());
    await tester.pump(const Duration(milliseconds: 1300));
    expect(preview, findsNothing);
  });

  for (final reader in [false, true]) {
    Future<Finder> openSeekBar(WidgetTester tester) async {
      player.seekZone = await tester.runAsync(() async => Zone.current);
      await tester.runAsync(() => setLrclibEnabled(true));
      await player.seed(player.state
          .copyWith(currentlyPlaying: song.copyWith(lengthSeconds: 120)));
      await pump(tester,
          child: MusicPlayer(
              lyricsLoader: (_, __, ___) async => const MusicLyrics.synced([
                    (start: Duration(seconds: 30), text: 'First cue'),
                    (start: Duration(seconds: 60), text: 'Second cue'),
                  ])));
      if (reader) {
        await tap(tester, 'music-player-lyrics');
        await tester.pumpAndSettle();
      }
      return find.byKey(
          ValueKey(reader ? 'music-lyrics-position' : 'music-player-progress'));
    }

    testWidgets('slow drags match the tapped timestamp (reader=$reader)',
        (tester) async {
      final progress = await openSeekBar(tester);
      final center = tester.getCenter(progress);
      final drag = await tester.startGesture(center - const Offset(48, 0));
      await tester.pump(const Duration(milliseconds: 150));
      for (var i = 0; i < 6; i++) {
        await drag.moveBy(const Offset(8, 0));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(player.sought, isNull);
      expect(tester.widget<Slider>(progress).value, closeTo(60000, 1));
      await drag.up();
      await tester.pumpAndSettle();
      final dragged = player.sought;
      expect(dragged, const Duration(seconds: 60));
      await tester.tap(progress);
      await tester.pumpAndSettle();
      expect(player.sought, dragged);
    });

    testWidgets('canceling either finger discards a seek (reader=$reader)',
        (tester) async {
      final progress = await openSeekBar(tester);
      final center = tester.getCenter(progress);
      for (final cancelFirst in [false, true]) {
        final first = await tester.startGesture(center);
        await first.moveBy(const Offset(32, 0));
        await tester.pump();
        final second = await tester.startGesture(center - const Offset(32, 0));
        await second.moveBy(const Offset(24, 0));
        await (cancelFirst ? first.cancel() : first.up());
        await tester.pump();
        expect(player.sought, isNull);
        await second.moveBy(const Offset(24, 0));
        await (cancelFirst ? second.up() : second.cancel());
        await tester.pumpAndSettle();
        expect(player.sought, isNull);
      }
      await tester.tap(progress);
      await tester.pumpAndSettle();
      expect(player.sought, isNotNull);
    });

    testWidgets(
        'decoder duration retires a pending Music seek (reader=$reader)',
        (tester) async {
      final progress = await openSeekBar(tester);
      final old = tester.widget<Slider>(progress);
      expect(old.max, 120000);
      final drag = await tester.startGesture(tester.getCenter(progress));
      await drag.moveBy(const Offset(32, 0));
      await tester.pump();
      old.onChangeStart!(30000);
      old.onChanged!(60000);
      await tester.pump();
      const measured = Duration(seconds: 90);
      player.reportMusicDecoderDuration(player.state.currentQueueId!,
          player.playbackPositionGeneration, measured);
      await player.seed(player.state.copyWith(
          mediaEvent: const MediaEvent<Duration>(
              state: MediaState.playing,
              type: MediaEventType.durationChanged,
              value: measured)));
      await tester.pumpAndSettle();
      old.onChangeEnd!(45000);
      await drag.moveBy(const Offset(12, 0));
      await drag.up();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(player.sought, isNull);
      expect(tester.widget<Slider>(progress).max, 90000);
    });
  }

  for (final scale in [1.0, 1.25, 2.0, 2.5]) {
    testWidgets(
        'short landscape reader keeps timing and seek accessible at $scale',
        (tester) async {
      player.seekZone = await tester.runAsync(() async => Zone.current);
      await tester.runAsync(() => setLrclibEnabled(true));
      await player.seed(player.state.copyWith(
          currentlyPlaying: song.copyWith(
              musicMetadata: const MusicMetadata(
                  title:
                      'A synthetic two-line title\nfor the small landscape reader',
                  artist: 'Singer'))));
      await pump(tester,
          size: const Size(568, 320),
          scale: scale,
          child: MusicPlayer(
              lyricsLoader: (_, __, ___) async => const MusicLyrics.synced(
                  [(start: Duration(seconds: 30), text: 'Synthetic cue')],
                  source: 'Saved fixture')));
      await tap(tester, 'music-player-lyrics');
      await tester.pumpAndSettle();
      await tap(tester, 'music-lyrics-timing');
      await tester.pumpAndSettle();
      final saveOffline = find.text('Save lyrics offline');
      await tester.ensureVisible(saveOffline);
      await tester.pumpAndSettle();
      expect(saveOffline.hitTestable(), findsOneWidget);
      final later = find.text('Later');
      await tester.ensureVisible(later);
      await tester.pumpAndSettle();
      expect(later.hitTestable(), findsOneWidget);
      await changeLyricsTiming(tester, 'Later');
      expect(find.text('+100 ms'), findsOneWidget);
      final lyric = find.widgetWithText(ListTile, 'Synthetic cue');
      await Scrollable.ensureVisible(tester.element(lyric), alignment: 0.5);
      await tester.pumpAndSettle();
      expect(lyric.hitTestable(), findsOneWidget);
      final slider = find.byKey(const ValueKey('music-lyrics-position'));
      expect(slider.hitTestable(), findsOneWidget);
      final drag = await tester.startGesture(tester.getCenter(slider));
      await drag.moveBy(const Offset(24, 0));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('music-lyrics-seek-preview')),
          findsOneWidget);
      expect(player.sought, isNull);
      await drag.up();
      await tester.pumpAndSettle();
      expect(player.sought, isNotNull);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Lyrics uses a measured duration when the listing is unknown',
      (tester) async {
    await tester.runAsync(() => setLrclibEnabled(true));
    await player.seed(player.state
        .copyWith(currentlyPlaying: song.copyWith(lengthSeconds: null)));
    player.reportMusicDecoderDuration(player.state.currentQueueId!,
        player.playbackPositionGeneration, const Duration(seconds: 90));
    await pump(tester,
        child: MusicPlayer(
            lyricsLoader: (_, __, ___) async => const MusicLyrics.synced(
                [(start: Duration(seconds: 30), text: 'First cue')])));
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<Slider>(find.byKey(const ValueKey('music-lyrics-position')))
            .max,
        90000);
  });

  testWidgets('Lyrics retires a scrub when the next song starts',
      (tester) async {
    await tester.runAsync(() => setLrclibEnabled(true));
    await pump(tester, child: MusicPlayer(lyricsLoader: (_, __, id) async {
      if (id == next.videoId) {
        return const MusicLyrics.synced([
          (start: Duration.zero, text: 'Next timed line'),
        ]);
      }
      return const MusicLyrics.synced([
        (start: Duration(seconds: 30), text: 'At playback'),
        (start: Duration(seconds: 60), text: 'At scrub'),
      ], breakStarts: [
        Duration(seconds: 45)
      ]);
    }));
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    final progress = find.byKey(const ValueKey('music-lyrics-position'));
    final slider = tester.widget<Slider>(progress);
    final preview = find.byKey(const ValueKey('music-lyrics-seek-preview'));
    final target = find.widgetWithText(ListTile, 'At scrub');
    expect(tester.widget<ListTile>(target).selected, isFalse);
    slider.onChangeStart!(30000);
    slider.onChanged!(45000);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(preview).data, '00:45');
    expect(
        tester
            .widget<ListTile>(find.widgetWithText(ListTile, 'At playback'))
            .selected,
        isFalse);
    slider.onChanged!(62000);
    await tester.pumpAndSettle();
    expect(player.sought, isNull);
    expect(tester.widget<Text>(preview).data, contains('At scrub'));
    expect(tester.widget<ListTile>(target).selected, isTrue);
    slider.onChangeEnd!(62000);
    await tester.pumpAndSettle();
    expect(player.sought, const Duration(seconds: 62));
    await tester.pump(const Duration(milliseconds: 1300));
    expect(preview, findsNothing);

    final cancelled = await tester.startGesture(tester.getCenter(progress));
    await cancelled.moveBy(const Offset(24, 0));
    await tester.pump();
    expect(preview, findsOneWidget);
    await cancelled.cancel();
    await tester.pumpAndSettle();
    expect(player.sought, const Duration(seconds: 62));
    expect(preview, findsNothing);

    final portraitSlider = tester.widget<Slider>(progress);
    portraitSlider.onChanged!(68000);
    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    portraitSlider.onChangeEnd!(68000);
    expect(player.sought, const Duration(seconds: 62));
    expect(preview, findsNothing);
    expect(progress, findsOneWidget);

    final oldSlider = tester.widget<Slider>(progress);
    oldSlider.onChanged!(69000);
    await player.seed(
        player.state.copyWith(currentlyPlaying: next, position: Duration.zero));
    await tester.pumpAndSettle();
    oldSlider.onChangeEnd!(69000);
    expect(player.sought, const Duration(seconds: 62));
    expect(tester.widget<Slider>(progress).value, 0);
    expect(preview, findsNothing);
    expect(target, findsNothing);
    expect(find.text('Next timed line'), findsOneWidget);
  });

  testWidgets('Lyrics applies the current profile text preferences',
      (tester) async {
    await tester.runAsync(() async {
      await setLrclibEnabled(true);
      final otherProfile = await db.createProfile('Another lyrics reader');
      const preferences = MusicLyricsReaderPreferences(
          size: MusicLyricsTextSize.large,
          alignment: MusicLyricsTextAlignment.center);
      await preferences.save(db);
      final other = MusicLyricsReaderPreferences.forDatabase(
          db.forProfile(otherProfile.id));
      expect(other.size, MusicLyricsTextSize.medium);
      expect(other.alignment, MusicLyricsTextAlignment.start);
    });
    await pump(tester,
        size: const Size(320, 568),
        scale: 1.5,
        child: MusicPlayer(
            lyricsLoader: (_, __, ___) async =>
                const MusicLyrics.plain('First line\nSecond line')));
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    final text = tester.widget<SelectableText>(find.byType(SelectableText));
    expect(text.style?.fontSize, MusicLyricsTextSize.large.fontSize);
    expect(text.textAlign, TextAlign.center);
    await tap(tester, 'music-lyrics-appearance');
    await tester.pumpAndSettle();
    expect(find.text('Text size'), findsOneWidget);
    expect(find.text('Alignment'), findsOneWidget);
    expect(find.text('Show continuation lines'), findsNothing);
    expect(find.text('Trim surrounding whitespace'), findsNothing);
    expect(tester.takeException(), isNull);
    await pressAndroidBack(tester);
    expect(find.byKey(const ValueKey('music-lyrics-reader')), findsOneWidget);
  });

  testWidgets('Synced lyrics appearance preserves words and seeks on reopen',
      (tester) async {
    final otherProfile = await tester.runAsync(() async {
      await setLrclibEnabled(true);
      const preferences = MusicLyricsReaderPreferences(
          size: MusicLyricsTextSize.large,
          alignment: MusicLyricsTextAlignment.center);
      await preferences.save(db);
      return (await db.createProfile('Another lyrics listener')).id;
    });
    player.seekZone = await tester.runAsync(() async => Zone.current);
    await player
        .seed(player.state.copyWith(position: const Duration(seconds: 11)));
    final parsed = parseEnhancedLrc('[00:10]  <00:10>👋 <00:11>again  \n'
        '  Translation  \n'
        '[00:20]Next');
    final lyrics = MusicLyrics.synced(parsed.lines,
        wordsByCue: parsed.wordsByCue,
        displayTextByCue: parsed.displayTextByCue);
    await pump(tester,
        size: const Size(400, 640),
        scale: 1.5,
        child: MusicPlayer(lyricsLoader: (_, __, ___) async => lyrics));
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();

    Finder display(String text) => find.byWidgetPredicate((w) =>
        w is Text && (w.data == text || w.textSpan?.toPlainText() == text));
    void expectHighlighted(String displayText) {
      final text = tester.widget<Text>(display(displayText));
      final spans = (text.textSpan! as TextSpan).children!.cast<TextSpan>();
      expect(
          spans
              .singleWhere(
                  (s) => s.style?.decoration == TextDecoration.underline)
              .text,
          'again');
      expect(text.textAlign, TextAlign.center);
    }

    Future<void> toggle(String label, bool checked,
        bool Function(MusicLyricsReaderPreferences) saved) async {
      final appearance = find.byKey(const ValueKey('music-lyrics-appearance'));
      await tester.runAsync(() => tester.tap(appearance));
      await tester.pumpAndSettle();
      final item = find.ancestor(
          of: find.text(label),
          matching:
              find.byWidgetPredicate((w) => w is CheckedPopupMenuItem<Object>));
      expect(
          tester.widget<CheckedPopupMenuItem<Object>>(item).checked, checked);
      await tester.ensureVisible(item);
      await tester.pumpAndSettle();
      await chooseAndWait(tester, item,
          () => saved(MusicLyricsReaderPreferences.forDatabase(db)));
    }

    expectHighlighted('  👋 again  \n  Translation  ');
    await toggle('Trim surrounding whitespace', false, (p) => p.trim);
    expectHighlighted('👋 again  \n  Translation');
    await toggle('Show continuation lines', true, (p) => !p.multiline);
    expectHighlighted('👋 again');
    await toggle('Trim surrounding whitespace', true, (p) => !p.trim);
    expectHighlighted('  👋 again  ');

    await pressAndroidBack(tester);
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expectHighlighted('  👋 again  ');
    final row = find.ancestor(
        of: display('  👋 again  '), matching: find.byType(ListTile));
    expect(tester.widget<ListTile>(row).titleTextStyle?.fontSize,
        MusicLyricsTextSize.large.fontSize);
    await tester.tap(row);
    expect(player.sought, const Duration(seconds: 10));
    expect(lyrics.cues.first.text, '👋 again');
    expect(lyrics.wordsByCue[0]!.last.start, const Duration(seconds: 11));

    final other =
        MusicLyricsReaderPreferences.forDatabase(db.forProfile(otherProfile!));
    expect(other.multiline, isTrue);
    expect(other.trim, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Lyrics timing survives reopening and isolates tracks and profiles',
      (tester) async {
    final profile = db.profileId;
    final other = await tester.runAsync(() async {
      await setLrclibEnabled(true);
      return db.createProfile('Another lyrics listener');
    });
    player.seekZone = await tester.runAsync(() async => Zone.current);
    await pump(tester, child: MusicPlayer(lyricsLoader: (_, __, id) async {
      if (id == next.videoId) {
        return const MusicLyrics.synced([
          (start: Duration(seconds: 1), text: 'Next song line'),
        ]);
      }
      return const MusicLyrics.synced([
        (start: Duration(milliseconds: 50), text: 'Opening line'),
        (start: Duration(milliseconds: 179950), text: 'Last line'),
      ]);
    }));

    Future<void> openTiming() async {
      await tap(tester, 'music-player-lyrics');
      await tester.pumpAndSettle();
      await tap(tester, 'music-lyrics-timing');
    }

    Future<void> useProfile(String id) async {
      await tester.runAsync(() async {
        await db.useProfile(id);
        await setLrclibEnabled(true);
        app.profileChanged(id);
      });
      await tester.pumpAndSettle();
    }

    final opening = find.widgetWithText(ListTile, 'Opening line');
    final last = find.widgetWithText(ListTile, 'Last line');
    await openTiming();
    await changeLyricsTiming(tester, 'Later');
    expect(tester.widget<ListTile>(last).onTap, isNull);
    await changeLyricsTiming(tester, 'Earlier');
    await changeLyricsTiming(tester, 'Earlier');
    expect(find.text('-100 ms'), findsOneWidget);
    await tester.tap(opening);
    expect(player.sought, Duration.zero);

    final staleSeek = tester.widget<ListTile>(opening).onTap!;
    player.sought = null;
    await player.seed(player.state.copyWith(currentlyPlaying: next));
    staleSeek();
    expect(player.sought, isNull);
    await tester.pumpAndSettle();
    expect(opening, findsNothing);
    expect(find.widgetWithText(ListTile, 'Next song line'), findsOneWidget);
    await tap(tester, 'music-lyrics-timing');
    expect(find.text('0 ms'), findsOneWidget);
    await pressAndroidBack(tester);

    await player.seed(player.state.copyWith(currentlyPlaying: song));
    await openTiming();
    expect(find.text('-100 ms'), findsOneWidget);
    await useProfile(other!.id);
    expect(find.byKey(const ValueKey('music-lyrics-timing')), findsNothing);
    await pressAndroidBack(tester);
    await openTiming();
    expect(find.text('0 ms'), findsOneWidget);
    await changeLyricsTiming(tester, 'Later');
    expect(find.text('+100 ms'), findsOneWidget);
    await pressAndroidBack(tester);

    await useProfile(profile);
    await openTiming();
    expect(find.text('-100 ms'), findsOneWidget);
    await changeLyricsTiming(tester, 'Reset timing');
    expect(find.text('0 ms'), findsOneWidget);
    await pressAndroidBack(tester);
    await openTiming();
    expect(find.text('0 ms'), findsOneWidget);
    await tester.tap(opening);
    expect(player.sought, const Duration(milliseconds: 50));
    await pressAndroidBack(tester);
  });

  testWidgets(
      'A lyric database miss on a captioned track never fetches speech text',
      (tester) async {
    final previousService = service;
    final captions = _CaptionService();
    service = captions;
    addTearDown(() => service = previousService);
    await tester.runAsync(() => setLrclibEnabled(true));
    final captioned = song.copyWith(
        captions: [
          Caption('English (auto-generated)', 'en', '/api/v1/captions/song')
        ],
        playbackConnection:
            BackendPlayback(const Server(url: 'https://playing.example')));
    await player.seed(player.state.copyWith(currentlyPlaying: captioned));
    var lookups = 0;
    await pump(tester, child: MusicPlayer(lyricsLoader: (_, __, ___) async {
      lookups++;
      return const MusicLyrics.unavailable();
    }));
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(find.text('No lyrics available for this track'), findsOneWidget);
    expect(lookups, 1);
    expect(captions.requests, 0);
    await pressAndroidBack(tester);
    expect(player.state.position, const Duration(seconds: 30));
  });

  testWidgets(
      'Lyrics distinguishes plain text, instrumental, and a provider error',
      (tester) async {
    await tester.runAsync(() => setLrclibEnabled(true));
    var calls = 0;
    await pump(tester, child: MusicPlayer(lyricsLoader: (_, __, ___) async {
      calls++;
      if (calls == 1) throw StateError('temporary service failure');
      if (calls == 2) {
        return const MusicLyrics.plain('First line\nSecond line',
            source: 'LRCLIB');
      }
      return const MusicLyrics.instrumental(source: 'LRCLIB');
    }));
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(find.text('Unable to load lyrics'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Retry'));
    await tester.pumpAndSettle();
    expect(find.text('First line\nSecond line'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-lines')), findsNothing);
    await pressAndroidBack(tester);
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(find.text('Instrumental'), findsOneWidget);
    await pressAndroidBack(tester);
    expect(calls, 3);
  });

  testWidgets('Lyrics drops a late database response after consent is revoked',
      (tester) async {
    await tester.runAsync(() => setLrclibEnabled(true));
    final pending = Completer<MusicLyrics>();
    await pump(tester,
        child: MusicPlayer(lyricsLoader: (_, __, ___) => pending.future));
    await tap(tester, 'music-player-lyrics');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => setLrclibEnabled(false));
    pending.complete(const MusicLyrics.plain('Stale result'));
    await tester.pumpAndSettle();
    expect(find.text('Stale result'), findsNothing);
    expect(find.text('No lyrics available for this track'), findsOneWidget);
    await pressAndroidBack(tester);
  });

  testWidgets('Lyrics opens a saved correction and invalidates its editor',
      (tester) async {
    const videoId = 'correction1';
    final recording = song.copyWith(videoId: videoId);
    await player.seed(player.state.copyWith(currentlyPlaying: recording));
    await tester.runAsync(() async {
      await setLrclibEnabled(true);
      await MusicOfflineLyrics(db).save(
        videoId,
        const MusicLyrics.plain('Offline automatic line'),
        track: recording.musicMetadata!,
        durationSeconds: recording.lengthSeconds,
      );
      await MusicLyricsCorrections(db.forProfile(db.profileId)).save(
        videoId,
        const MusicLyricsCorrection(
          MusicLyrics.plain('Saved line', source: 'LRCLIB'),
          edited: true,
        ),
      );
    });
    var automaticLookups = 0;
    await pump(tester, child: MusicPlayer(lyricsLoader: (_, __, ___) async {
      automaticLookups++;
      return const MusicLyrics.unavailable();
    }));

    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(find.text('Saved line'), findsOneWidget);
    expect(find.text('Offline automatic line'), findsNothing);
    expect(find.text('LRCLIB'), findsOneWidget);
    expect(find.text('Edited on this device'), findsOneWidget);
    expect(automaticLookups, 0);
    await tester.tap(find.byTooltip('Correct lyrics match'));
    await tester.pumpAndSettle();
    expect(find.byType(TextFormField), findsNWidgets(3));

    await player.seed(player.state.copyWith(currentlyPlaying: next));
    await tester.pumpAndSettle();
    expect(find.byType(TextFormField), findsNothing);
    expect(find.text('Saved line'), findsNothing);
    await pressAndroidBack(tester);
    expect(find.text('No lyrics available for this track'), findsOneWidget);
    await pressAndroidBack(tester);

    await tester.runAsync(() async {
      await setLrclibEnabled(false);
      await MusicLyricsCorrections(db.forProfile(db.profileId)).save(
        videoId,
        const MusicLyricsCorrection(MusicLyrics.unavailable()),
      );
    });
    await player.seed(player.state.copyWith(currentlyPlaying: recording));
    await tap(tester, 'music-player-lyrics');
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Offline automatic line'), findsNothing);
    expect(find.text('Lyrics match discarded'), findsOneWidget);
    await pressAndroidBack(tester);
  });

  testWidgets('the active profile controls cover corners in Now Playing',
      (tester) async {
    await pump(tester);
    final artwork = find.byKey(const ValueKey('music-player-artwork'));
    BorderRadiusGeometry? corners() =>
        (tester.widget<Container>(artwork).decoration! as BoxDecoration)
            .borderRadius;

    expect(corners(), isNot(BorderRadius.zero));
    await tester.runAsync(() async {
      final other = await db.createProfile('Another listener');
      await MusicCoverCorners.square.save(db);
      expect(MusicCoverCorners.forDatabase(db.forProfile(other.id)),
          MusicCoverCorners.rounded);
    });
    await tester.pump();
    expect(corners(), BorderRadius.zero);
    expect(player.state.currentlyPlaying, song);

    await tester.runAsync(() => MusicCoverCorners.rounded.save(db));
    await tester.pump();
    expect(corners(), isNot(BorderRadius.zero));
  });

  testWidgets('Now Playing animates only the painted cover within fixed bounds',
      (tester) async {
    await pump(tester);
    final frame = find.byKey(const ValueKey('music-player-artwork'));
    final pixels =
        find.descendant(of: frame, matching: find.byType(MusicPlaybackArtwork));
    final cover = find.byWidgetPredicate((widget) =>
        widget is Semantics &&
        widget.properties.image == true &&
        widget.properties.label == 'Album');
    final bounds = tester.getRect(frame);
    final paused = tester.getRect(pixels);
    final transport = find.byKey(const ValueKey('music-player-play'));
    final nextQueue = find.byKey(const ValueKey('music-player-queue'));
    final transportBounds = tester.getRect(transport);
    final queueBounds = tester.getRect(nextQueue);

    void expectFixedLayout(String action) {
      expect(tester.getRect(frame), bounds);
      expect(tester.getRect(cover), bounds);
      final node = tester.getSemantics(cover);
      final data = node.getSemanticsData();
      expect(data.label, 'Album');
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      expect(node.hintOverrides?.onTapHint, action);
      expect(tester.getRect(transport), transportBounds);
      expect(tester.getRect(nextQueue), queueBounds);
      final center = tester.getRect(pixels).center;
      expect(center.dx, closeTo(bounds.center.dx, 0.01));
      expect(center.dy, closeTo(bounds.center.dy, 0.01));
      expect(player.state.playQueue, [next.videoId]);
      expect(player.state.currentQueueId, song.videoId);
    }

    expect(paused.width, closeTo(bounds.width * 0.92, 0.01));
    expect(paused.height, closeTo(bounds.height * 0.92, 0.01));
    expectFixedLayout('Play');
    final edge = Offset(bounds.left + 2, bounds.center.dy);
    expect(paused.contains(edge), isFalse);
    await tester.tapAt(edge);
    expect(player.state.mediaCommand?.type, MediaCommandType.play);
    expect(player.state.isPlaying, isFalse);

    await player.seed(player.state.copyWith(isPlaying: true));
    await tester.pump();
    expect(tester.getRect(pixels).width, closeTo(paused.width, 0.01));
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getRect(pixels).width,
        allOf(greaterThan(paused.width), lessThan(bounds.width)));
    expectFixedLayout('Pause');
    await tester.pump(const Duration(milliseconds: 160));
    expect(tester.getRect(pixels), bounds);
    expectFixedLayout('Pause');
    await tester.tapAt(edge);
    expect(player.state.mediaCommand?.type, MediaCommandType.pause);
    expect(player.state.isPlaying, isTrue);

    await player.seed(player.state.copyWith(isPlaying: false));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getRect(pixels).width,
        allOf(greaterThan(paused.width), lessThan(bounds.width)));
    await tester.pump(const Duration(milliseconds: 160));
    expect(tester.getRect(pixels).width, closeTo(paused.width, 0.01));
    expectFixedLayout('Play');
  });

  testWidgets('Now Playing snaps cover targets when motion becomes limited',
      (tester) async {
    final motion = ValueNotifier((MotionPreference.system, false));
    addTearDown(motion.dispose);
    await pump(tester,
        child: ValueListenableBuilder(
          valueListenable: motion,
          builder: (context, value, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: value.$2),
            child: MotionScope(preference: value.$1, child: child!),
          ),
          child: const MusicPlayer(),
        ));
    final frame = find.byKey(const ValueKey('music-player-artwork'));
    final pixels =
        find.descendant(of: frame, matching: find.byType(MusicPlaybackArtwork));
    final width = tester.getRect(frame).width;
    final pausedWidth = width * 0.92;

    for (final policy in [
      (MotionPreference.reduced, false),
      (MotionPreference.off, false),
      (MotionPreference.system, true),
    ]) {
      motion.value = (MotionPreference.system, false);
      await tester.pump();
      await player.seed(player.state.copyWith(isPlaying: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.getRect(pixels).width,
          allOf(greaterThan(pausedWidth), lessThan(width)));

      motion.value = policy;
      await tester.pump();
      expect(tester.getRect(pixels).width, closeTo(width, 0.01));
      await player.seed(player.state.copyWith(isPlaying: false));
      await tester.pump();
      expect(tester.getRect(pixels).width, closeTo(pausedWidth, 0.01));
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.getRect(pixels).width, closeTo(pausedWidth, 0.01));
    }
  });

  for (final (size, scale) in [
    (const Size(320, 568), 2.5),
    (const Size(390, 844), 1.0),
    (const Size(680, 320), 1.0),
    (const Size(1024, 720), 2.0),
  ]) {
    testWidgets('music artwork and controls fit $size at text scale $scale',
        (tester) async {
      await pump(tester, size: size, scale: scale);
      final artwork =
          tester.getSize(find.byKey(const ValueKey('music-player-artwork')));
      expect(artwork.width, artwork.height);
      if (size == const Size(390, 844)) {
        expect(artwork.width, greaterThanOrEqualTo(350));
        expect(
            tester
                .getBottomRight(find.byKey(const ValueKey('music-player-play')))
                .dy,
            lessThanOrEqualTo(size.height));
      }
      expect(find.text('Singer'), findsWidgets);
      expect(find.text('Album'), findsOneWidget);
      await tester
          .ensureVisible(find.byKey(const ValueKey('music-player-repeat')));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'short landscape keeps repeat and the whole Play button above Sound',
      (tester) async {
    const family = 'LandscapeControlsRoboto';
    await loadRoboto(tester, family);
    final track = originalPerformance.copyWith(
        lengthSeconds: 750,
        musicMetadata: const MusicMetadata(
            title: 'Fixture Audio Loop', artist: 'Fixture Ensemble'));
    await player.seed(
        player.state.copyWith(currentlyPlaying: track, videos: [track, next]));
    player.reportMusicAbRepeatControls(MusicAbRepeatControls(
        generation: player.backendPlaybackGeneration,
        sourceRevision: 0,
        mark: () => true,
        clear: () {}));
    await pump(tester, size: const Size(720, 264), fontFamily: family);
    final play = find.byKey(const ValueKey('music-player-play'));
    final sound = find.byKey(const ValueKey('music-player-sound'));
    expect(tester.getRect(play).bottom,
        lessThanOrEqualTo(tester.getRect(sound).top));
    expect(play.hitTestable(), findsOneWidget);
    expect(find.text('Fixture Audio Loop').hitTestable(), findsOneWidget);
    expect(find.text('Fixture Ensemble').hitTestable(), findsOneWidget);
    expect(find.text('A–B repeat').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  const density = 300 / 160;
  const systemBars = EdgeInsets.symmetric(vertical: 24);
  const headerHeight = 48.0;
  final landscapePane =
      Size(1480 / density, 720 / density - systemBars.vertical - headerHeight);
  for (final (pane, scale, loop) in [
    (landscapePane, 1.6, false),
    (landscapePane, 1.0, false),
    (const Size(480, 288), 1.6, false),
    (const Size(480, 288), 1.6, true),
    (landscapePane, 1.6, true),
  ]) {
    testWidgets(
        'landscape transport fits above pinned actions at scale $scale '
        'on $pane with active loop $loop', (tester) async {
      final family = 'LandscapeTransportRoboto$scale${pane.width}$loop';
      await loadRoboto(tester, family);
      const artist = 'Fixture Ensemble - Topic';
      final duration = Duration(hours: loop ? 1 : 0, minutes: 12, seconds: 30);
      final track = originalPerformance.copyWith(
          lengthSeconds: duration.inSeconds,
          musicMetadata: const MusicMetadata(
              title: 'Fixture Audio Loop',
              artist: artist,
              artistCredits: [
                MusicArtistCredit(name: artist, id: 'UCabcdefghijklmnopqrstuv'),
              ]));
      player.seekZone = await tester.runAsync(() async => Zone.current);
      await player.seed(player.state.copyWith(
          currentlyPlaying: track,
          videos: [track, next],
          position: loop
              ? const Duration(hours: 1, minutes: 4, seconds: 56)
              : const Duration(seconds: 56),
          isPlaying: true));
      player.reportMusicAbRepeatControls(MusicAbRepeatControls(
          generation: player.backendPlaybackGeneration,
          sourceRevision: 0,
          start: loop ? const Duration(hours: 1) : null,
          end: loop ? const Duration(hours: 1, minutes: 10) : null,
          mark: () => true,
          clear: () {}));
      await pump(tester, size: pane, scale: scale, fontFamily: family);

      final play = find.byKey(const ValueKey('music-player-play'));
      final sound = find.byKey(const ValueKey('music-player-sound'));
      final versions = find.byKey(const ValueKey('music-player-versions'));
      void checkTransport() {
        final bounds = tester.getRect(play);
        expect(bounds.bottom, lessThanOrEqualTo(tester.getRect(sound).top));
        expect((Offset.zero & pane).intersect(bounds), bounds);
        expect(play.hitTestable(), findsOneWidget);
      }

      checkTransport();
      expect(sound.hitTestable(), findsOneWidget);
      expect(versions.hitTestable(), findsOneWidget);
      expect(find.text('Fixture Audio Loop').hitTestable(), findsOneWidget);
      final byline = find.widgetWithText(TextButton, 'Fixture Ensemble');
      final marker = find.text(loop ? 'A 1:00:00 – B 1:10:00' : 'A–B repeat');
      final progress = find.byKey(const ValueKey('music-player-progress'));
      final elapsed = tester.getRect(find.text(loop ? '1:04:56' : '00:56'));
      final total = tester.getRect(find.text(loop ? '1:12:30' : '12:30'));
      expect(elapsed.center.dy, total.center.dy);
      expect(elapsed.right, lessThanOrEqualTo(total.left));
      final slider = tester.getRect(progress);
      expect(elapsed.left, greaterThanOrEqualTo(slider.left));
      expect(total.right, lessThanOrEqualTo(slider.right));
      for (final target in [marker, byline, progress]) {
        if (loop || pane != landscapePane) {
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          checkTransport();
        }
        expect(target.hitTestable(), findsOneWidget);
      }
      await tester.drag(progress, const Offset(80, 0));
      await tester.pumpAndSettle();
      expect(player.sought, greaterThan(duration ~/ 2));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('short landscape keeps artwork beside reachable transport',
      (tester) async {
    await pump(tester, size: const Size(568, 256));
    final art = find.byKey(const ValueKey('music-player-artwork'));
    final before = tester.getRect(art);
    final play =
        tester.getRect(find.byKey(const ValueKey('music-player-play')));
    expect(play.left, greaterThan(before.right));
    expect(play.bottom, lessThanOrEqualTo(256));
    await tap(tester, 'music-player-queue');
    expect(find.byType(MusicQueue), findsOneWidget);
    await tap(tester, 'music-player-close-queue');
    expect(tester.getRect(art), before);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Now Playing styles resize the same artwork and keep controls', (
    tester,
  ) async {
    await pump(tester, size: const Size(390, 844));
    final artwork = find.byType(MusicPlayerArtwork);
    final artworkState = tester.state(artwork);
    final classicSize = tester.widget<MusicPlayerArtwork>(artwork).size;

    await tester.runAsync(() => MusicNowPlayingStyle.largeArtwork.save(db));
    await tester.pump();
    expect(
      tester.widget<MusicPlayerArtwork>(artwork).size,
      greaterThan(classicSize),
    );
    expect(tester.state(artwork), same(artworkState));

    await tester.runAsync(() => MusicNowPlayingStyle.compact.save(db));
    await tester.pump();
    expect(
      tester.widget<MusicPlayerArtwork>(artwork).size,
      lessThan(classicSize),
    );
    expect(tester.state(artwork), same(artworkState));
    await tap(tester, 'music-player-queue');
    expect(find.byType(MusicQueue), findsOneWidget);
    await tap(tester, 'music-player-close-queue');

    await tester.runAsync(() => MusicNowPlayingStyle.largeArtwork.save(db));
    await pump(tester, size: const Size(320, 568), scale: 2.5);
    final play = find.byKey(const ValueKey('music-player-play'));
    await tester.ensureVisible(play);
    await tester.pumpAndSettle();
    expect(play.hitTestable(), findsOneWidget);
    await pump(tester, size: const Size(568, 256));
    expect(tester.getRect(artwork).right, lessThan(tester.getRect(play).left));
    expect(tester.state(artwork), same(artworkState));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Solid Now Playing removes only the decorative artwork backdrop',
    (tester) async {
      await pump(tester);
      final backdrop = find.byKey(
        const ValueKey('music-player-artwork-background'),
      );
      final artwork = find.byType(MusicPlayerArtwork);
      final artworkState = tester.state(artwork);
      final play = find.byKey(const ValueKey('music-player-play'));
      final playElement = tester.element(play);

      for (final (palette, themeMode) in [
        for (final palette in ThemePalette.values) (palette, ThemeMode.light),
        (ThemePalette.gruvbox, ThemeMode.dark),
      ]) {
        await tester.runAsync(() async {
          await settings.setThemePalette(palette);
          await settings.setThemeMode(themeMode);
        });
        await tester.pump();
        final gradient = tester
            .widgetList<DecoratedBox>(
              find.descendant(
                of: backdrop,
                matching: find.byType(DecoratedBox),
              ),
            )
            .map((box) => (box.decoration as BoxDecoration).gradient)
            .whereType<LinearGradient>()
            .single;
        final colors = Theme.of(tester.element(play)).colorScheme;
        final light = colors.brightness == Brightness.light;
        for (final scrim in gradient.colors) {
          final artwork = light ? Colors.black : Colors.white;
          final background =
              Color.alphaBlend(scrim, artwork).computeLuminance();
          for (final foreground in [
            colors.onSurfaceVariant,
            if (palette == ThemePalette.gruvbox) colors.primary,
          ]) {
            final text = foreground.computeLuminance();
            final contrast = light
                ? (background + 0.05) / (text + 0.05)
                : (text + 0.05) / (background + 0.05);
            expect(contrast, greaterThanOrEqualTo(4.5),
                reason: '$palette $themeMode $foreground');
          }
        }
      }

      await tester.runAsync(() => MusicPlayerBackground.solid.save(db));
      await tester.pump();
      expect(backdrop, findsNothing);
      expect(tester.state(artwork), same(artworkState));
      expect(tester.element(play), same(playElement));

      await tester.runAsync(() => MusicPlayerBackground.artwork.save(db));
      await tester.pump();
      expect(backdrop, findsOneWidget);
      expect(tester.state(artwork), same(artworkState));
      expect(tester.element(play), same(playElement));
    },
  );

  Future<String> writeBackdropArtwork(WidgetTester tester) async {
    // The mock Android catalog accepts only slash-rooted paths. On Windows
    // keep the fixture on this checkout's drive for a root-relative path.
    final root = Platform.isWindows ? Directory.current : Directory.systemTemp;
    final directory = (await tester
        .runAsync(() => root.createTemp('videre-player-background-')))!;
    final file = File('${directory.path}/cover.png');
    addTearDown(() async {
      if (await file.exists()) await file.delete();
      await directory.delete();
    });
    await tester.runAsync(() async {
      final recorder = PictureRecorder();
      Canvas(recorder)
        ..drawRect(const Rect.fromLTWH(0, 0, 16, 8),
            Paint()..color = const Color(0xffff0000))
        ..drawRect(const Rect.fromLTWH(0, 8, 16, 8),
            Paint()..color = const Color(0xff0000ff));
      final picture = recorder.endRecording();
      final image = await picture.toImage(16, 16);
      final png = await image.toByteData(format: ImageByteFormat.png);
      image.dispose();
      picture.dispose();
      await file.writeAsBytes(png!.buffer.asUint8List());
    });
    return Platform.isWindows
        ? file.path.substring(file.path.indexOf(':') + 1).replaceAll(r'\', '/')
        : file.path;
  }

  Future<void> waitForBackdrop(WidgetTester tester, Finder finder) async {
    await tester.runAsync(() async {
      final clock = Stopwatch()..start();
      while (finder.evaluate().isEmpty &&
          clock.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    expect(finder, findsOneWidget);
  }

  testWidgets('Now Playing gradient uses the current device cover colors',
      (tester) async {
    await seedDeviceQueue(tester,
        embeddedArt: await writeBackdropArtwork(tester));
    await tester.runAsync(() => MusicPlayerBackground.gradient.save(db));
    await pump(tester, disableAnimations: true);

    final backdrop =
        find.byKey(const ValueKey('music-player-artwork-background'));
    final palette = find.byKey(const ValueKey('music-player-artwork-gradient'));
    final play = find.byKey(const ValueKey('music-player-play'));
    expect(backdrop, findsOneWidget);
    expect(palette, findsNothing);

    final entries = player.state.offlineVideos;
    await player
        .seed(player.state.copyWith(offlineCurrentlyPlaying: entries.last));
    await tester.pump();
    await waitForBackdrop(tester, palette);

    final decoration =
        tester.widget<DecoratedBox>(palette).decoration as BoxDecoration;
    final stops = (decoration.gradient! as LinearGradient).colors;
    expect(stops.any((color) => color.r > color.b + 0.08), isTrue);
    expect(stops.any((color) => color.b > color.r + 0.08), isTrue);
    final label = Theme.of(tester.element(play)).colorScheme.onSurfaceVariant;
    for (final stop in stops) {
      expect(
          (label.computeLuminance() + 0.05) / (stop.computeLuminance() + 0.05),
          greaterThanOrEqualTo(4.5));
    }

    await player
        .seed(player.state.copyWith(offlineCurrentlyPlaying: entries.first));
    await tester.pump();
    expect(palette, findsNothing);
    expect(backdrop, findsOneWidget);
    expect(play.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Now Playing moving artwork stops when motion or visibility changes',
      (tester) async {
    await seedDeviceQueue(tester,
        embeddedArt: await writeBackdropArtwork(tester));
    await player.seed(player.state
        .copyWith(offlineCurrentlyPlaying: player.state.offlineVideos.last));
    await tester.runAsync(() => MusicPlayerBackground.movingArtwork.save(db));
    const enabled = (MotionPreference.system, false, true);
    final visibility = ValueNotifier(enabled);
    addTearDown(visibility.dispose);
    await pump(tester,
        child: ValueListenableBuilder(
          valueListenable: visibility,
          builder: (context, value, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: value.$2),
            child: MotionScope(
              preference: value.$1,
              child: TickerMode(enabled: value.$3, child: child!),
            ),
          ),
          child: const MusicPlayer(),
        ));

    final backdrop =
        find.byKey(const ValueKey('music-player-artwork-background'));
    final movement = find.byKey(const ValueKey('music-player-moving-artwork'));
    await waitForBackdrop(tester, movement);
    final initial = tester.widget<FractionalTranslation>(movement).translation;
    await tester.pump(const Duration(seconds: 4));
    expect(tester.widget<FractionalTranslation>(movement).translation,
        isNot(initial));

    for (final policy in [
      (MotionPreference.reduced, false, true),
      (MotionPreference.off, false, true),
      (MotionPreference.system, true, true),
      (MotionPreference.system, false, false),
    ]) {
      visibility.value = policy;
      await tester.pump();
      expect(movement, findsNothing);
      expect(backdrop, findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(tester.hasRunningAnimations, isFalse);

      visibility.value = enabled;
      await tester.pump();
      expect(movement, findsOneWidget);
    }

    final binding = tester.binding;
    final initialLifecycle = binding.lifecycleState;
    addTearDown(() => binding.handleAppLifecycleStateChanged(
        initialLifecycle ?? AppLifecycleState.resumed));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(movement, findsNothing);
    expect(backdrop, findsOneWidget);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(movement, findsOneWidget);

    final navigator = Navigator.of(tester.element(backdrop));
    unawaited(navigator.push<void>(PageRouteBuilder(
      opaque: false,
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, __, ___) => const SizedBox.expand(),
    )));
    await tester.pump();
    expect(movement, findsNothing);
    expect(backdrop, findsOneWidget);
    navigator.pop();
    await tester.pump();
    expect(movement, findsOneWidget);

    await player.seed(player.state.copyWith(isMini: true));
    await tester.pump();
    expect(movement, findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final (size, scale) in [
    (const Size(360, 630), 1.0),
    (const Size(320, 568), 2.5),
    (const Size(568, 256), 1.0),
    (const Size(640, 480), 1.0),
  ]) {
    testWidgets('Sound and Versions stay pinned at $size scale $scale',
        (tester) async {
      player.seekZone = await tester.runAsync(() async => Zone.current);
      final previous = musicCatalogService;
      final catalog = _PerformancesCatalog();
      musicCatalogService = catalog;
      addTearDown(() => musicCatalogService = previous);
      await player.seed(player.state.copyWith(
          videos: [originalPerformance, next],
          currentlyPlaying: originalPerformance));
      await pump(tester, size: size, scale: scale);
      final sound = find.byKey(const ValueKey('music-player-sound'));
      final versions = find.byKey(const ValueKey('music-player-versions'));
      final actions = [sound, versions];
      final bounds = actions.map(tester.getRect).toList();
      if (size.height == 256) {
        final play = find.byKey(const ValueKey('music-player-play'));
        expect(
            tester.getRect(play).bottom, lessThanOrEqualTo(bounds.first.top));
        expect(play.hitTestable(), findsOneWidget);
      }
      void checkActions() {
        for (final (index, button) in actions.indexed) {
          expect(button.hitTestable(), findsOneWidget);
          expect(tester.getRect(button), bounds[index]);
          expect(bounds[index].shortestSide, greaterThanOrEqualTo(48));
        }
      }

      checkActions();
      final viewport = find.byKey(const ValueKey('music-now-playing-scroll'));
      await tester.drag(viewport, const Offset(0, -320));
      await tester.pumpAndSettle();
      expect(player.sought, isNull);
      checkActions();
      final rail = find.byKey(const ValueKey('music-player-actions'));
      await tester.drag(rail, const Offset(-300, 0));
      await tester.pumpAndSettle();
      checkActions();
      await tester.tap(sound);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('music-sound-scroll')), findsOneWidget);
      await pressAndroidBack(tester);
      checkActions();
      await tester.tap(versions);
      await tester.pumpAndSettle();
      expect(catalog.searches, hasLength(1));
      catalog.searches.single.complete([coverPerformance]);
      await tester.pumpAndSettle();
      await pressAndroidBack(tester);
      checkActions();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'large text keeps the tablet sleep count readable beside pinned actions',
      (tester) async {
    await player
        .seed(player.state.copyWith(hasTimer: true, sleepTracksRemaining: 2));
    await pump(tester, size: const Size(640, 480), scale: 2.5);
    final count = find.text('2 tracks left');
    await tester.ensureVisible(count);
    await tester.pumpAndSettle();
    expect(count.hitTestable(), findsOneWidget);
    final label = find.descendant(of: count, matching: find.byType(RichText));
    expect(
        tester.renderObject<RenderParagraph>(label).didExceedMaxLines, isFalse);
    expect(find.byKey(const ValueKey('music-player-sound')).hitTestable(),
        findsOneWidget);
  });

  testWidgets(
      'wrapped repeat controls keep Play above pinned Sound at large text',
      (tester) async {
    const family = 'PlaybackControlsRoboto';
    await loadRoboto(tester, family);
    final track = originalPerformance.copyWith(
        lengthSeconds: 750,
        musicMetadata: const MusicMetadata(
            title: 'Fixture Audio Loop', artist: 'Fixture Ensemble'));
    await player.seed(
        player.state.copyWith(currentlyPlaying: track, videos: [track, next]));
    await pump(tester,
        size: const Size(360, 672), scale: 2, fontFamily: family);
    final play = find.byKey(const ValueKey('music-player-play'));
    final sound = find.byKey(const ValueKey('music-player-sound'));
    final art = find.byKey(const ValueKey('music-player-artwork'));
    final before = tester.getRect(art);
    const start = Duration(seconds: 62);
    for (final (a, b) in const [
      (null, null),
      (start, null),
      (start, Duration(seconds: 145)),
    ]) {
      player.reportMusicAbRepeatControls(MusicAbRepeatControls(
          generation: player.backendPlaybackGeneration,
          sourceRevision: 0,
          start: a,
          end: b,
          mark: () => true,
          clear: () {}));
      await tester.pumpAndSettle();
      expect(tester.getRect(play).bottom,
          lessThanOrEqualTo(tester.getRect(sound).top),
          reason: '$a to $b');
      expect(play.hitTestable(), findsOneWidget);
      expect(sound.hitTestable(), findsOneWidget);
      expect(tester.getRect(art).height, lessThan(before.height));
    }
    player.reportMusicAbRepeatControls(null);
    await tester.pumpAndSettle();
    expect(tester.getRect(art), before);
    expect(tester.takeException(), isNull);
  });

  for (final font in [null, 'LongTitleRoboto']) {
    testWidgets(
        'narrow Now Playing wraps the complete title with reduced motion (${font ?? 'default'})',
        (tester) async {
      if (font != null) await loadRoboto(tester, font);
      const fullTitle = 'The Night Train Across the Water and Through the City '
          'with Closing Reprise';
      final longSong = song.copyWith(
          musicMetadata: const MusicMetadata(
              title: fullTitle, artist: 'Long-title artist'));
      await pump(tester,
          size: const Size(320, 568),
          scale: 2.5,
          disableAnimations: true,
          fontFamily: font);
      await player.seed(player.state.copyWith(currentlyPlaying: longSong));
      await tester.pump();
      final title = find.byKey(const ValueKey('music-player-title'));
      final fade = find.byKey(const ValueKey('music-player-metadata'));
      expect(tester.widget<FadeTransition>(fade).opacity.value, 1);
      expect(tester.widget<Text>(title).data, fullTitle);
      final paragraph = tester.renderObject<RenderParagraph>(title);
      expect(paragraph.didExceedMaxLines, isFalse);
      final first = paragraph.getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 3));
      final last = paragraph.getBoxesForSelection(TextSelection(
          baseOffset: fullTitle.lastIndexOf('Reprise'),
          extentOffset: fullTitle.length));
      expect(last.last.top, greaterThan(first.first.top));
      expect(last.last.bottom, lessThanOrEqualTo(paragraph.size.height));

      final viewport = find.byKey(const ValueKey('music-now-playing-scroll'));
      await Scrollable.ensureVisible(tester.element(title), alignment: 1);
      await tester.pumpAndSettle();
      final endOfTitle = paragraph.localToGlobal(last.last.toRect().center);
      expect(tester.getRect(viewport).contains(endOfTitle), isTrue);
      final sound = find.byKey(const ValueKey('music-player-sound'));
      expect(paragraph.localToGlobal(last.last.toRect().bottomCenter).dy,
          lessThanOrEqualTo(tester.getTopLeft(sound).dy));
      expect(
          find.descendant(of: fade, matching: find.bySemanticsLabel(fullTitle)),
          findsOneWidget);
      expect(tester.widget<FadeTransition>(fade).opacity.value, 1);
      final play = find.byKey(const ValueKey('music-player-play'));
      await tester.ensureVisible(play);
      await tester.pumpAndSettle();
      expect(play.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  final advisoryBadge =
      find.byKey(const ValueKey('music-player-content-advisory'));

  ValueNotifier<PlayingMusicContentAdvisory?> trackAdvisories() {
    final advisories = ValueNotifier<PlayingMusicContentAdvisory?>(null);
    player.reportedMusicAdvisory = advisories;
    addTearDown(advisories.dispose);
    return advisories;
  }

  PlayingMusicContentAdvisory trackAdvisory(
          IdedVideo entry, MusicContentAdvisory advisory) =>
      (
        queueId: playbackQueueId(entry),
        generation: player.backendPlaybackGeneration,
        advisory: advisory,
      );

  testWidgets('Now Playing reports only the current known music advisory',
      (tester) async {
    final advisories = trackAdvisories();
    final unlabeled = song.copyWith(
        musicMetadata: const MusicMetadata(
            title: 'Singer’s explicit version', artist: 'Singer'));
    await player.seed(player.state.copyWith(currentlyPlaying: unlabeled));
    await pump(tester);
    expect(advisoryBadge, findsNothing);
    expect(find.bySemanticsLabel('Explicit'), findsNothing);

    advisories.value = trackAdvisory(unlabeled, MusicContentAdvisory.explicit);
    await tester.pump();
    expect(find.text('Explicit'), findsOneWidget);
    expect(find.bySemanticsLabel('Explicit'), findsOneWidget);
    final explicit = tester.getSemantics(advisoryBadge);
    expect(explicit.flagsCollection.isLiveRegion, isTrue);
    expect(explicit.label, 'Explicit');

    await player
        .seed(player.state.copyWith(position: const Duration(seconds: 35)));
    advisories.value = trackAdvisory(unlabeled, MusicContentAdvisory.explicit);
    await tester.pump();
    final progressed = tester.getSemantics(advisoryBadge);
    expect(progressed.id, explicit.id);
    expect(progressed.label, 'Explicit');
    expect(find.bySemanticsLabel('Explicit'), findsOneWidget);

    advisories.value = trackAdvisory(unlabeled, MusicContentAdvisory.clean);
    await tester.pump();
    expect(find.text('Explicit'), findsNothing);
    expect(find.text('Clean'), findsOneWidget);
    expect(find.bySemanticsLabel('Clean'), findsOneWidget);
    advisories.value = null;
    await tester.pump();
    expect(advisoryBadge, findsNothing);
    expect(find.bySemanticsLabel('Clean'), findsNothing);
  });

  testWidgets('Now Playing isolates advisories across previews and generations',
      (tester) async {
    final advisories = trackAdvisories();
    final first = song.copyWith(queueEntryId: 'advisory-first');
    final second = song.copyWith(
        queueEntryId: 'advisory-second',
        musicMetadata: const MusicMetadata(
            title: 'Alternate take of the same song', artist: 'Singer'));
    expect(first.videoId, second.videoId);
    expect(playbackQueueId(first), isNot(playbackQueueId(second)));
    await player.seed(player.state
        .copyWith(videos: [first, second], currentlyPlaying: first));
    advisories.value = trackAdvisory(first, MusicContentAdvisory.explicit);
    await pump(tester);
    expect(find.text('Explicit'), findsOneWidget);
    final artwork = find.byKey(const ValueKey('music-player-artwork'));
    final artworkRect = tester.getRect(artwork);

    player.previewMusicEntry = second;
    await player
        .seed(player.state.copyWith(position: const Duration(seconds: 32)));
    // The pending track's indeterminate indicator animates until it mounts.
    // Allow the finite metadata transition to finish while it is still pending.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Alternate take of the same song'), findsOneWidget);
    expect(advisoryBadge, findsNothing);
    expect(tester.getRect(artwork), artworkRect);
    advisories.value = trackAdvisory(second, MusicContentAdvisory.clean);
    await tester.pump();
    expect(advisoryBadge, findsNothing);

    // Cancelling the preview shows the active occurrence again.
    advisories.value = trackAdvisory(first, MusicContentAdvisory.explicit);
    player.previewMusicEntry = null;
    await player
        .seed(player.state.copyWith(position: const Duration(seconds: 33)));
    await tester.pumpAndSettle();
    expect(find.text('Explicit'), findsOneWidget);
    expect(tester.getRect(artwork), artworkRect);

    await player.seed(player.state.copyWith(currentlyPlaying: second));
    await tester.pumpAndSettle();
    expect(advisoryBadge, findsNothing);
    advisories.value = (
      queueId: playbackQueueId(second),
      generation: player.backendPlaybackGeneration - 1,
      advisory: MusicContentAdvisory.explicit,
    );
    await tester.pump();
    expect(advisoryBadge, findsNothing);
    advisories.value = trackAdvisory(second, MusicContentAdvisory.clean);
    await tester.pump();
    expect(find.bySemanticsLabel('Clean'), findsOneWidget);
  });

  testWidgets('an advisory keeps linked artists and transport accessible',
      (tester) async {
    const artist = 'Linked artist with a long name';
    final linked = song.copyWith(
        musicMetadata: const MusicMetadata(
            title: 'The final movement after the long evening performance',
            artist: artist,
            artistCredits: [
          MusicArtistCredit(name: artist, id: 'UCabcdefghijklmnopqrstuv'),
        ]));
    final advisories = trackAdvisories();
    await player.seed(player.state.copyWith(currentlyPlaying: linked));
    await pump(tester,
        size: const Size(320, 568), scale: 2.5, disableAnimations: true);
    final artistButton = find.widgetWithText(TextButton, artist);
    await tester.ensureVisible(artistButton);
    await tester.pumpAndSettle();
    final focus = Focus.of(tester.element(find.text(artist)));
    focus.requestFocus();
    await tester.pump();

    advisories.value = trackAdvisory(linked, MusicContentAdvisory.explicit);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.text(artist))), same(focus));
    expect(focus.hasFocus, isTrue);
    expect(tester.widget<TextButton>(artistButton).onPressed, isNotNull);
    await tester.ensureVisible(advisoryBadge);
    await tester.pumpAndSettle();
    expect(find.text('Explicit').hitTestable(), findsOneWidget);
    final play = find.byKey(const ValueKey('music-player-play'));
    await tester.ensureVisible(play);
    await tester.pumpAndSettle();
    expect(play.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final (source, present, catalogCover, savedCover, savedFrame) in [
    ('admitted download', true, true, false, false),
    ('admitted download', false, true, false, true),
    ('admitted download', true, true, true, true),
    ('explicit download', true, true, false, false),
    ('explicit download', true, false, false, true),
    ('explicit download', true, true, true, true),
    ('pinned download', true, true, true, false),
    ('replaced pinned download', true, true, true, false),
    ('pinned offline', true, true, true, false),
    ('replaced pinned offline', true, true, true, false),
    ('stream', true, false, false, false),
    ('stream', true, true, true, false),
  ]) {
    testWidgets(
        'Music artwork for $source (poster: $present, catalog: $catalogCover, saved: $savedCover, frame: $savedFrame)',
        (tester) async {
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger;
      final documents = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('videre-music-poster-')))!;
      messenger.setMockMethodCallHandler(
          pathProvider, (_) async => documents.path);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(pathProvider, null);
        await documents.delete(recursive: true);
      });
      late String poster;
      File? coverFile;
      File? frameFile;
      late Server server;
      late DownloadedVideo saved;
      const songId = 'stockSong01';
      final idSong = song.copyWith(videoId: songId);
      final frame = ImageObject(
          'medium', 'https://i.ytimg.com/vi/$songId/mqdefault.jpg', 320, 180);
      final cover = ImageObject(
          null, 'https://lh3.googleusercontent.com/album=w512-h512', 512, 512);
      final music = MusicMetadata(
          title: 'Song',
          artist: 'Singer',
          thumbnails: [frame, if (catalogCover) cover]);
      await tester.runAsync(() async {
        await db.upsertServer(
            const Server(url: 'https://inv.example', inUse: true));
        await app.initState();
        server = app.state.server!;
        final audio = AdaptiveFormat(
            null,
            '128000',
            null,
            'https://inv.example/audio?itag=251',
            '251',
            'audio/webm; codecs="opus"',
            '12345',
            '1700000000000',
            'RECTANGULAR',
            'webm',
            'opus',
            null,
            null);
        final proof = DownloadPlaybackProvenance.create(
            video: idSong.copyWith(adaptiveFormats: [audio]),
            server: server,
            audioOnly: true,
            container: DownloadContainer.webm,
            audio: audio,
            videoFormat: null,
            byteLength: 12345,
            sha256: 'a' * 64)!;
        saved = DownloadedVideo(
            videoId: songId,
            title: 'Saved song',
            accountId: server.accountId,
            downloadComplete: true,
            audioOnly: true,
            container: DownloadContainer.webm,
            quality: 'audio',
            lengthSeconds: 180,
            musicMetadata: music,
            playbackProvenance: proof);
        await db.upsertDownload(saved);
        poster = await saved.thumbnailPath;
        final bytes = base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAACAAAAASCAIAAAC1qksFAAAAKklEQVR4nGP4z8BAEiJNNRlo1IJRC4ajBaTq+P+fgSQ0asGoBaMW/GcAAMouzU/PxmgLAAAAAElFTkSuQmCC');
        if (present) {
          await File(poster).writeAsBytes(bytes);
        }
        if (savedCover) {
          coverFile = (await saved.songCoverFile)!;
          await coverFile!.parent.create(recursive: true);
          await coverFile!.writeAsBytes(bytes);
        }
        if (savedFrame) {
          frameFile = (await saved.stockSongPosterFile)!;
          await frameFile!.parent.create(recursive: true);
          await frameFile!.writeAsBytes(bytes);
        }
      });

      final pin = switch (source) {
        'pinned download' ||
        'pinned offline' =>
          musicDownloadFingerprint(saved),
        'replaced pinned download' ||
        'replaced pinned offline' =>
          musicDownloadFingerprint(saved.copyWith(quality: 'previous')),
        _ => null,
      };
      final queued = idSong.copyWith(
          videoThumbnails: [frame],
          musicMetadata: music,
          explicitMusicDownload: pin);
      final explicit =
          source == 'explicit download' || source.endsWith(' offline');
      final offline = saved.copyWith(explicitMusicDownload: pin);
      final admitted = source == 'admitted download';
      await player.seed(player.state.copyWith(
          videos: explicit ? [] : [queued, next],
          offlineVideos: explicit ? [offline] : [],
          offlineCurrentlyPlaying: explicit ? offline : null,
          currentlyPlaying: explicit
              ? null
              : queued.copyWith(
                  playbackConnection: BackendPlayback(server),
                  playbackSourceId: admitted
                      ? DownloadPlaybackSource('file:///song', null, saved, {})
                      : null,
                  downloadPlaybackOnly: admitted)));
      // A playback route can supply a thumbnail server even without a selected
      // server. Keep the catalog cache out of these local file checks.
      final catalog = _OfflineArtworkCache();
      Widget offlineArtwork(Widget child) =>
          RepositoryProvider<MusicArtworkCache>.value(
              value: catalog, child: ServerScope(server: null, child: child));
      await pump(tester,
          size: const Size(1024, 720),
          child: offlineArtwork(const MusicPlayer()));

      final showsLocal = source != 'stream' &&
          !source.startsWith('replaced') &&
          (savedCover || savedFrame);
      final files = find.byWidgetPredicate(
          (widget) => widget is Image && widget.image is FileImage);
      Future<void> finishLocalCoverReads() async {
        if (pin != null) await tester.pumpAndSettle();
        final lookups = tester
            .widgetList<FutureBuilder<File?>>(find.byType(FutureBuilder<File?>))
            .map((widget) => widget.future!)
            .toList();
        if (lookups.isEmpty) return;
        var pending = lookups.length;
        for (final lookup in lookups) {
          unawaited(lookup.then<void>((_) {
            pending--;
          }));
        }
        final decoded = find.descendant(
            of: files,
            matching: find.byWidgetPredicate(
                (widget) => widget is RawImage && widget.image != null));
        bool waiting() =>
            pending > 0 ||
            (showsLocal && decoded.evaluate().length < lookups.length);
        await tester.runAsync(() async {
          final clock = Stopwatch()..start();
          while (waiting() && clock.elapsed < const Duration(seconds: 5)) {
            await Future<void>.delayed(const Duration(milliseconds: 1));
            await tester.pump();
          }
        });
        await tester.pump();
        expect(waiting(), isFalse,
            reason: 'The mounted cover reads must finish');
      }

      final proxy = find.byType(Thumbnail);
      const queueKey = 'music-queue-$songId';
      final queue = find.byKey(const ValueKey(queueKey));
      void verifyArtwork(String artworkKey, IconData note) {
        final artwork = find.byKey(ValueKey(artworkKey));
        expect(artwork, findsOneWidget);
        final local = find.descendant(of: artwork, matching: files);
        final coverWidget = find.descendant(of: artwork, matching: proxy);
        if (queued.explicitMusicDownload != null) {
          expect(
              find.descendant(
                  of: artwork, matching: find.byType(CommunityMusicArtwork)),
              findsNothing);
        }
        if (showsLocal) {
          final file = tester.widget<Image>(local).image as FileImage;
          expect(file.file.path, (savedCover ? coverFile! : frameFile!).path);
          expect(file.file.path, isNot(poster));
          expect(coverWidget, findsNothing);
          expect(find.descendant(of: artwork, matching: find.byIcon(note)),
              findsNothing);
        } else if (source == 'stream') {
          expect(local, findsNothing);
          final thumbnail = tester.widget<Thumbnail>(coverWidget);
          expect(thumbnail.useInvidiousProxy, isTrue);
          expect(thumbnail.images!.map((image) => image.url), [
            if (catalogCover) cover.url,
            '/vi/$songId/mqdefault.jpg',
          ]);
        } else {
          expect(local, findsNothing);
          expect(coverWidget, findsNothing);
          expect(find.descendant(of: artwork, matching: find.byIcon(note)),
              findsOneWidget);
        }
      }

      await finishLocalCoverReads();
      verifyArtwork('music-player-artwork', Icons.music_note);
      if (showsLocal) {
        final decoded = find.byWidgetPredicate(
            (widget) => widget is RawImage && widget.image != null);
        for (final seconds in [145, 146]) {
          await player.seed(
              player.state.copyWith(position: Duration(seconds: seconds)));
          // Inspect the tick itself. Settling would hide a one-frame fallback.
          await tester.pump();
          for (final key in [
            'music-player-artwork',
            'music-player-artwork-background'
          ]) {
            expect(
                find.descendant(
                    of: find.byKey(ValueKey(key)), matching: decoded),
                findsOneWidget,
                reason:
                    '$key must retain the decoded cover on a position tick');
          }
        }
      }
      expect(queue, findsOneWidget);
      verifyArtwork(queueKey, Icons.music_note);
      await pump(tester, child: offlineArtwork(const MusicMiniPlayer()));
      await finishLocalCoverReads();
      verifyArtwork('music-mini-artwork', Icons.music_note_rounded);
      if (source == 'pinned download') {
        // The file pin stays valid when new catalog artwork is saved.
        final replacement = saved.copyWith(
            musicMetadata: MusicMetadata(
                title: 'Song',
                artist: 'Singer',
                thumbnails: [
              ImageObject(
                  null, 'https://lh3.googleusercontent.com/newcover', 512, 512)
            ]));
        await tester.runAsync(() async {
          final path = (await replacement.songCoverFile)!.path;
          coverFile = await coverFile!.copy(path);
          await db.upsertDownload(replacement);
        });
        await finishLocalCoverReads();
        verifyArtwork('music-mini-artwork', Icons.music_note_rounded);
        await player.seed(
            player.state.copyWith(position: const Duration(seconds: 147)));
        await tester.pump();
        await finishLocalCoverReads();
        verifyArtwork('music-mini-artwork', Icons.music_note_rounded);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('only the active queue occurrence uses the hydrated artwork',
      (tester) async {
    const id = 'stockSong01';
    final queued = song.copyWith(videoId: id, queueEntryId: 'first');
    final second = queued.copyWith(queueEntryId: 'second');
    final frame = ImageObject('high', '/vi/$id/hqdefault.jpg', 480, 360);
    final playing = second.copyWith(
        videoThumbnails: [frame],
        musicMetadata: const MusicMetadata(
            title: 'Song', artist: 'Singer', isArtTrack: true));
    await player.seed(player.state.copyWith(
        videos: [queued, second],
        playedVideos: const ['first'],
        playQueue: ListQueue<String>(),
        currentlyPlaying: playing));
    await pump(tester,
        size: const Size(1024, 720),
        child: const ServerScope(server: null, child: MusicPlayer()));

    MusicPlaybackArtwork artwork(String occurrence) =>
        tester.widget<MusicPlaybackArtwork>(find.descendant(
            of: find.byKey(ValueKey('music-queue-$occurrence')),
            matching: find.byType(MusicPlaybackArtwork)));
    expect(artwork('first').video, same(queued));
    expect(artwork('first').video!.videoThumbnails, isEmpty);
    expect(artwork('second').video, same(playing));
    expect(artwork('second').video!.videoThumbnails.single, frame);
    expect(artwork('second').music!.isArtTrack, isTrue);
  });

  testWidgets(
      'portrait Lyrics and transport are visible with a long song title',
      (tester) async {
    final longSong = song.copyWith(
      isListed: true,
      musicMetadata: const MusicMetadata(
        title: 'James Brown - People Get Up And Drive That Funky Soul',
        artist: 'Uttkarsh Narayan',
      ),
    );
    await player.seed(player.state.copyWith(currentlyPlaying: longSong));
    await pump(tester,
        size: const Size(360, 720),
        child: const Padding(
          padding: EdgeInsets.only(top: 70, bottom: 24),
          child: MusicPlayer(),
        ));

    // The real player shares the viewport with Android bars and a toolbar.
    // All primary and secondary controls should be reachable without a scroll.
    final rail = find.byKey(const ValueKey('music-player-actions'));
    final footer = find.byKey(const ValueKey('music-player-queue'));
    expect(tester.getRect(rail).bottom,
        lessThanOrEqualTo(tester.getTopLeft(footer).dy));
    for (final control in [
      'play',
      'queue',
      'sleep',
      'sound',
      'audio-quality'
    ]) {
      expect(find.byKey(ValueKey('music-player-$control')).hitTestable(),
          findsOneWidget);
    }
    final lyrics = find.byKey(const ValueKey('music-player-lyrics'));
    expect(lyrics.hitTestable(), findsOneWidget);
    expect(find.byTooltip('Lyrics'), findsOneWidget);
    expect(find.byTooltip('Reload playback').hitTestable(), findsOneWidget);
    expect(find.byKey(const ValueKey('music-instance-quick')).hitTestable(),
        findsOneWidget);
    await tester.tap(lyrics);
    await tester.pumpAndSettle();
    expect(find.text('Enable LRCLIB lyrics?'), findsOneWidget);
    await pressAndroidBack(tester);
    expect(tester.takeException(), isNull);
  });

  for (final television in [false, true]) {
    testWidgets(
        'Music quick control opens Instances without switching when no other instance is saved (TV: $television)',
        (tester) async {
      final previousTv = app_main.isTv;
      app_main.isTv = television;
      addTearDown(() => app_main.isTv = previousTv);
      const primary = Server(url: 'https://primary.example');
      await tester.runAsync(() async {
        await db.upsertServer(primary);
        await db.useServer(primary);
      });
      final active = song.copyWith(
          isListed: true, playbackConnection: BackendPlayback(primary));
      final requested = player.instanceSelections = [];
      await player.seed(player.state
          .copyWith(currentlyPlaying: active, videos: [active, next]));
      await tester.runAsync(() => PlaybackSessionPersistence.pendingWrites);
      await pump(tester,
          size: television ? const Size(960, 640) : const Size(390, 844),
          child: MusicPlayer(television: television));
      BackButtonInterceptor.add(player.handleBackButton,
          zIndex: 2, ifNotYetIntercepted: true);
      addTearDown(() => BackButtonInterceptor.remove(player.handleBackButton));

      final action = find.widgetWithText(TextButton, 'Instances');
      Future<void> openPicker() async {
        await tap(tester, 'music-instance-quick');
        await tester.pumpAndSettle();
        expect(action.hitTestable(), findsOneWidget);
      }

      await openPicker();
      if (television) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(action);
      }
      await tester.pumpAndSettle();
      final page = tester.widget<InstancesScreen>(find.byType(InstancesScreen));
      expect(page.activity, InstanceActivity.music);
      expect(page.television, television);
      expect(find.text('Add instance'), findsOneWidget);
      await pressAndroidBack(tester);
      expect(find.byType(InstancesScreen), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(player.state.isMini, isFalse);
      expect(player.state.currentlyPlaying, same(active));
      expect(player.state.position, const Duration(seconds: 30));
      expect(requested, isEmpty);

      await tester.runAsync(() =>
          db.upsertServer(primary.copyWith(id: 'secondary', name: 'Second')));
      await openPicker();
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(
          tester.widget<InstancesScreen>(find.byType(InstancesScreen)).activity,
          isNull);
      final accounts = find.text('Manage saved accounts');
      await tester.ensureVisible(accounts);
      await tester.pumpAndSettle();
      expect(accounts.hitTestable(), findsOneWidget);
      await pressAndroidBack(tester);

      await openPicker();
      player.prepareForInstanceSwitch();
      await tester.pump();
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.byType(InstancesScreen), findsNothing);
      expect(requested, isEmpty);
    });

    testWidgets(
        'Music quick control selects from the active profile on ${television ? 'TV' : 'phone'}',
        (tester) async {
      const primary = Server(url: 'https://music-first.example', name: 'First');
      const mounted = Server(url: 'https://music-other.example', name: 'Other');
      final preference = InstanceActivityPreference(
          primaryChoice: InstanceActivityPreferences.choiceId(primary));
      final route = (await tester.runAsync(() async {
        await db.upsertServer(primary);
        await db.upsertServer(mounted);
        await db.useServer(primary);
        await InstanceActivityPreferences.save(
            db, InstanceActivity.music, preference);
        final guest = await db.createProfile('Other listener');
        final guestOwner = db.forProfile(guest.id);
        await guestOwner.upsertServer(Server(
            profileId: guest.id,
            url: 'https://guest.example',
            name: 'Guest account'));
        await PlaybackInstanceFallback.saveSharing(guestOwner, true);
        return ActivityInstanceRoute.forPlaybackChoice(
            db, InstanceActivity.music, mounted);
      }))!;
      final active = song.copyWith(
          isListed: true,
          playbackConnection:
              BackendPlayback(route.primary, activityRoute: route));
      final requested = player.instanceSelections = [];
      await player.seed(player.state
          .copyWith(currentlyPlaying: active, videos: [active, next]));
      await pump(tester,
          size: television ? const Size(960, 640) : const Size(390, 844),
          child: MusicPlayer(television: television));

      final quick = find.byKey(const ValueKey('music-instance-quick'));
      final label =
          find.descendant(of: quick, matching: find.text('Instance: Other'));
      await tester.ensureVisible(quick);
      await tester.pump();
      expect(label.hitTestable(), findsOneWidget);

      Future<void> open() async {
        if (television) {
          final focus = Focus.of(tester.element(label));
          focus.requestFocus();
          await tester.pump();
          expect(focus.hasPrimaryFocus, isTrue);
          await tester.sendKeyEvent(LogicalKeyboardKey.select);
        } else {
          await tester.tap(quick);
        }
        await tester.pumpAndSettle();
      }

      await open();
      expect(find.widgetWithText(TextButton, 'Instances'), findsNothing);
      final current =
          find.widgetWithText(ListTile, 'Other · https://music-other.example');
      final first =
          find.widgetWithText(ListTile, 'First · https://music-first.example');
      expect(tester.widget<ListTile>(current).selected, isTrue);
      expect(find.textContaining('Guest account'), findsNothing);
      if (television) {
        final focus = Focus.of(
            tester.element(find.text('First · https://music-first.example')));
        focus.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(first);
      }
      await tester.pumpAndSettle();
      expect(requested.single.$1.accountId, primary.accountId);
      expect(requested.single.$2, player.playbackInstanceChoiceGeneration);
      expect(player.musicPlayRequests, isEmpty);
      expect(player.state.currentQueueId, song.videoId);
      expect(player.state.playQueue, [next.videoId]);
      expect(player.state.position, const Duration(seconds: 30));
      expect((await tester.runAsync(db.getCurrentlySelectedServer))?.accountId,
          primary.accountId);
      expect(
          InstanceActivityPreferences.preference(db, InstanceActivity.music)
              .primaryChoice,
          preference.primaryChoice);

      await open();
      player.prepareForInstanceSwitch();
      await tester.pump();
      await tester.tap(first);
      await tester.pumpAndSettle();
      expect(requested, hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Music quick control explains local playback without switching',
      (tester) async {
    final tracks = await seedDeviceQueue(tester);
    await pump(tester);
    final quick = find.byKey(const ValueKey('music-instance-quick'));
    const reason = 'Playing from a file on this device.';
    expect(find.descendant(of: quick, matching: find.text('On this device')),
        findsOneWidget);
    expect(find.descendant(of: quick, matching: find.byTooltip(reason)),
        findsOneWidget);
    await tap(tester, 'music-instance-quick');
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.text(reason)),
        findsOneWidget);
    expect(player.state.currentQueueId, tracks.first.playbackId);
    expect(player.musicPlayRequests, isEmpty);
    await pressAndroidBack(tester);
  });

  testWidgets('pinned phone controls work independently with large text',
      (tester) async {
    await tester.runAsync(() => setLrclibEnabled(true));
    await pump(tester,
        size: const Size(320, 568),
        scale: 2.0,
        child: MusicPlayer(
            lyricsLoader: (_, __, ___) async =>
                const MusicLyrics.plain('Footer lyric')));
    BackButtonInterceptor.add(player.handleBackButton,
        zIndex: 2, ifNotYetIntercepted: true);
    addTearDown(() => BackButtonInterceptor.remove(player.handleBackButton));

    final footer = find.byKey(const ValueKey('music-queue-footer'));
    final queue = find.byKey(const ValueKey('music-player-queue'));
    final sleep = find.byKey(const ValueKey('music-player-sleep'));
    final lyrics = find.byKey(const ValueKey('music-player-lyrics'));
    final sleepElement = tester.element(sleep);
    for (final control in [queue, sleep, lyrics]) {
      expect(find.descendant(of: footer, matching: control), findsOneWidget);
      expect(control.hitTestable(), findsOneWidget);
      final bounds = tester.getRect(control);
      expect(bounds.width, greaterThanOrEqualTo(48));
      expect(bounds.height, greaterThanOrEqualTo(48));
    }
    expect(tester.getRect(queue).overlaps(tester.getRect(sleep)), isFalse);
    expect(tester.getRect(queue).overlaps(tester.getRect(lyrics)), isFalse);
    expect(tester.getRect(sleep).overlaps(tester.getRect(lyrics)), isFalse);

    final timerDialog = find.byKey(const ValueKey('music-sleep-duration'));
    await tester.tap(sleep);
    await tester.pumpAndSettle();
    expect(timerDialog, findsOneWidget);
    await pressAndroidBack(tester);
    expect(timerDialog, findsNothing);
    expect(player.state.isMini, isFalse);
    expect(player.state.hasTimer, isFalse);

    player.sleepRemainingOverride = const Duration(minutes: 29, seconds: 59);
    await tester.tap(sleep);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Set timer'));
    await tester.pumpAndSettle();
    expect(player.state.hasTimer, isTrue);
    expect(tester.element(sleep), same(sleepElement));
    final countdown = find.descendant(of: sleep, matching: find.text('29:59'));
    expect(countdown.hitTestable(), findsOneWidget);
    final countdownText =
        find.descendant(of: countdown, matching: find.byType(RichText));
    expect(
        tester.renderObject<RenderParagraph>(countdownText).didExceedMaxLines,
        isFalse);

    player.sleepRemainingOverride = const Duration(minutes: 29, seconds: 58);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('29:58').hitTestable(), findsOneWidget);

    await tester.fling(sleep, const Offset(0, -180), 1250);
    await tester.pumpAndSettle();
    expect(find.byType(MusicQueue), findsNothing);
    expect(player.state.hasTimer, isTrue);

    await tester.tap(lyrics);
    await tester.pumpAndSettle();
    expect(find.text('Footer lyric'), findsOneWidget);
    await pressAndroidBack(tester);
    expect(find.text('Footer lyric'), findsNothing);
    expect(player.state.isMini, isFalse);
    expect(player.state.hasTimer, isTrue);

    await tester.fling(queue, const Offset(0, -180), 1250);
    await tester.pumpAndSettle();
    expect(find.byType(MusicQueue), findsOneWidget);
    await pressAndroidBack(tester);
    expect(find.byType(MusicQueue), findsNothing);
    expect(player.state.isMini, isFalse);
    expect(find.text('29:58').hitTestable(), findsOneWidget);
    final sleepIcon = find.descendant(
        of: sleep, matching: find.byIcon(Icons.bedtime_outlined));
    final sleepFocus = Focus.of(tester.element(sleepIcon));
    sleepFocus.requestFocus();
    await tester.pump();
    await tester.tap(sleep);
    await tester.pumpAndSettle();
    expect(player.state.hasTimer, isFalse);
    expect(sleepFocus.hasPrimaryFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('secondary music actions remain reachable with large text',
      (tester) async {
    player.sleep(const SleepTimer(duration: Duration(minutes: 5)));
    await pump(tester, size: const Size(320, 568), scale: 1.8);
    await tap(tester, 'music-player-sleep');
    expect(player.state.hasTimer, isFalse);
    await tap(tester, 'music-player-sound');
    await tester.pumpAndSettle();
    final increase = find.byKey(const ValueKey('playback-speed-increase'));
    await tester.ensureVisible(increase);
    await tester.tap(increase);
    await tester.pump();
    expect(player.state.speed, 1.05);
    Navigator.of(tester.element(increase)).pop();
    await tester.pumpAndSettle();
    await tap(tester, 'music-player-queue');
    expect(find.byType(MusicQueue), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Android Back closes both Music quality dialogs before the player',
      (tester) async {
    await pump(tester);
    BackButtonInterceptor.add(player.handleBackButton,
        name: 'miniPlayer', zIndex: 2, ifNotYetIntercepted: true);
    await tap(tester, 'music-player-audio-quality');
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await pressAndroidBack(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(player.state.isMini, isFalse);

    const quality = (itag: '140', bitrate: 128000, codec: 'AAC', trackId: null);
    player.musicAudioQuality = MusicAudioQualityMenu(
        videoId: song.videoId,
        choices: [quality],
        selected: null,
        effective: quality,
        saved: false,
        select: (_) async => fail('Dismissing must preserve the rendition'));
    await tap(tester, 'music-player-audio-quality');
    await tester.pumpAndSettle();
    expect(find.byType(SimpleDialog), findsOneWidget);
    await pressAndroidBack(tester);
    expect(find.byType(SimpleDialog), findsNothing);
    expect(player.state.isMini, isFalse);
    await pressAndroidBack(tester);
    expect(player.state.isMini, isTrue);
  });

  testWidgets('Android Back unwinds Music queue popup, selection and player',
      (tester) async {
    await pump(tester);
    BackButtonInterceptor.add(player.handleBackButton,
        name: 'miniPlayer', zIndex: 2, ifNotYetIntercepted: true);
    final originalInterceptors = BackButtonInterceptor.describe();

    await openSongActions(tester);
    expect(find.text('Save song'), findsOneWidget);
    await pressAndroidBack(tester);
    expect(find.text('Save song'), findsNothing);
    expect(player.state.isMini, isFalse);

    await tap(tester, 'music-player-queue');
    expect(find.byType(MusicQueue), findsOneWidget);

    await tap(tester, 'music-queue-menu-${next.videoId}');
    await tester.pumpAndSettle();
    expect(find.text('Remove from queue'), findsOneWidget);
    await pressAndroidBack(tester);
    expect(find.text('Remove from queue'), findsNothing);
    expect(find.byType(MusicQueue), findsOneWidget);
    expect(player.state.isMini, isFalse);

    await tap(tester, 'music-queue-select-mode');
    await tester.tap(find.byTooltip('Select all'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    await tap(tester, 'music-queue-selection-menu');
    await tester.pumpAndSettle();
    expect(find.text('Play next'), findsOneWidget);

    await pressAndroidBack(tester);
    expect(find.text('Play next'), findsNothing);
    expect(find.text('2 selected'), findsOneWidget);
    expect(player.state.isMini, isFalse);

    await pressAndroidBack(tester);
    expect(find.text('2 selected'), findsNothing);
    expect(find.byType(MusicQueue), findsOneWidget);
    expect(player.state.isMini, isFalse);

    await pressAndroidBack(tester);
    expect(find.byType(MusicQueue), findsNothing);
    expect(player.state.isMini, isFalse);
    expect(BackButtonInterceptor.describe(), originalInterceptors);
    await pressAndroidBack(tester);
    expect(player.state.isMini, isTrue);
    expect(tester.takeException(), isNull);
  });

  Finder queueFooterText(String text) => find.descendant(
      of: find.byKey(const ValueKey('music-player-queue')),
      matching: find.textContaining(text, findRichText: true));

  testWidgets(
      'phone queue previews the next occurrence while paused and locked',
      (tester) async {
    const title = 'Alternate take of the same song';
    const artist = 'Guest artist';
    final songs = assignPlaybackQueueIds([
      song,
      next,
      song.copyWith(
          musicMetadata: const MusicMetadata(title: title, artist: artist)),
    ]);
    await settings.saveSetting(SettingsValue(playerShuffle, 'true'));
    await player.seed(player.state.copyWith(
        videos: songs,
        currentlyPlaying: songs.first,
        playQueue: ListQueue.of([playbackQueueId(songs.last), next.videoId])));
    await pump(tester);
    final footer = find.byKey(const ValueKey('music-player-queue'));
    expect(settings.state.playerShuffleMode, isTrue);
    expect(player.state.isPlaying, isFalse);
    expect(queueFooterText('Next in queue'), findsWidgets);
    expect(queueFooterText(title), findsWidgets);
    expect(queueFooterText(artist), findsWidgets);
    final label = tester.semantics.find(footer).label;
    expect(label, contains('Queue'));
    expect(label, contains(title));
    expect(label, contains(artist));

    await tap(tester, 'music-player-queue');
    expect(find.byType(MusicQueue), findsOneWidget);
    await tap(tester, 'music-queue-lock');
    expect(find.text('Queue editing locked'), findsOneWidget);
    await pressAndroidBack(tester);
    expect(queueFooterText(title), findsWidgets);
    expect(tester.widget<TextButton>(footer).focusNode!.hasFocus, isTrue);
    expect(player.state.currentQueueId, playbackQueueId(songs.first));
    expect(player.nextCalls, 0);

    // A changed traversal may retain both the original source list and song.
    await player.seed(player.state.copyWith(
        playQueue: ListQueue.of([next.videoId, playbackQueueId(songs.last)])));
    await tester.pump();
    expect(queueFooterText(title), findsNothing);
    expect(queueFooterText('Singer'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone queue handles repeat modes and the end of a loaded page',
      (tester) async {
    player.queueComplete = false;
    await player.seed(player.state.copyWith(
        currentlyPlaying: next,
        playedVideos: [song.videoId],
        playQueue: ListQueue<String>()));
    await pump(tester);
    expect(queueFooterText('Queue'), findsWidgets);
    expect(queueFooterText('Next in queue'), findsNothing);

    await tester.runAsync(() => settings.setRepeatMode(PlayerRepeat.repeatAll));
    await tester.pump();
    expect(queueFooterText('Next in queue'), findsNothing);
    player.queueComplete = true;
    player.playlistLoadingRevision.value++;
    await tester.pump();
    expect(queueFooterText('Song'), findsWidgets);
    expect(queueFooterText('Singer'), findsWidgets);
    await tester.runAsync(() => settings.setRepeatMode(PlayerRepeat.repeatOne));
    await tester.pump();
    expect(queueFooterText('Next in queue'), findsNothing);
    await player.seed(player.state.copyWith(
        currentlyPlaying: song,
        playedVideos: [],
        playQueue: ListQueue.of([next.videoId])));
    await tester.pump();
    expect(queueFooterText('Next in queue'), findsWidgets);
    expect(queueFooterText('Singer'), findsWidgets);
  });

  testWidgets('phone queue previews local track tags after changing source',
      (tester) async {
    await pump(tester);
    expect(queueFooterText('Singer'), findsWidgets);
    await seedDeviceQueue(tester);
    await tester.pumpAndSettle();
    expect(queueFooterText('Finale'), findsWidgets);
    expect(queueFooterText('Device artist'), findsWidgets);
    expect(queueFooterText('Singer'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a narrow RTL queue preview keeps the full next song accessible',
      (tester) async {
    const title = 'الأغنية التالية من التسجيل الحي للحفلة الطويلة في المدينة';
    const artist = 'فرقة موسيقية مع ضيوف الحفل';
    final longSong = next.copyWith(
        musicMetadata: const MusicMetadata(title: title, artist: artist));
    await player.seed(player.state.copyWith(videos: [song, longSong]));
    await pump(tester,
        size: const Size(320, 568),
        scale: 2.1,
        child: const Directionality(
            textDirection: TextDirection.rtl, child: MusicPlayer()));
    final preview = find.byKey(const ValueKey('music-queue-next-preview'));
    final footer = find.byKey(const ValueKey('music-player-queue'));
    final paragraph = tester.renderObject<RenderParagraph>(preview);
    expect(paragraph.textDirection, TextDirection.rtl);
    expect(paragraph.didExceedMaxLines, isTrue);
    expect(footer.hitTestable(), findsOneWidget);
    expect(tester.getRect(footer).contains(tester.getCenter(preview)), isTrue);
    final label = tester.semantics.find(footer).label;
    expect(label, contains('Next in queue'));
    expect(label, contains(title));
    expect(label, contains(artist));
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone queue follows a pull, cancels and closes with Back',
      (tester) async {
    await pump(tester);
    BackButtonInterceptor.add(player.handleBackButton,
        zIndex: 2, ifNotYetIntercepted: true);
    addTearDown(() => BackButtonInterceptor.remove(player.handleBackButton));
    final entry = player.state.currentlyPlaying;
    final position = player.state.position;
    final footer = find.byKey(const ValueKey('music-player-queue'));
    final header = find.byKey(const ValueKey('music-queue-drag-header'));

    final cancelled = await tester.startGesture(tester.getCenter(footer));
    await cancelled.moveBy(const Offset(0, -36));
    await cancelled.moveBy(const Offset(0, -60));
    await tester.pump();
    final start = tester.getTopLeft(header).dy;
    await cancelled.moveBy(const Offset(0, -50));
    await tester.pump();
    expect(tester.getTopLeft(header).dy, closeTo(start - 50, 1));
    await cancelled.moveBy(const Offset(0, -430));
    await tester.pump();
    await cancelled.cancel();
    await tester.pumpAndSettle();
    expect(find.byType(MusicQueue), findsNothing);

    await tester.fling(footer, const Offset(0, -180), 1250);
    await tester.pumpAndSettle();
    expect(find.byType(MusicQueue), findsOneWidget);
    expect(header.hitTestable(), findsOneWidget);
    await tester.fling(header, const Offset(0, 180), 1250);
    await tester.pumpAndSettle();
    expect(find.byType(MusicQueue), findsNothing);
    expect(footer.hitTestable(), findsOneWidget);

    final holding = await tester.startGesture(tester.getCenter(footer));
    await holding.moveBy(const Offset(0, -35));
    await holding.moveBy(const Offset(0, -450));
    await tester.pump();
    await pressAndroidBack(tester);
    await holding.up();
    await tester.pumpAndSettle();
    expect(player.state.isMini, isFalse);
    expect(find.byType(MusicQueue), findsNothing);

    await tap(tester, 'music-player-queue');
    await pressAndroidBack(tester);
    expect(find.byType(MusicQueue), findsNothing);
    expect(player.state.isMini, isFalse);
    expect(player.state.currentlyPlaying, same(entry));
    expect(player.state.position, position);
    await pressAndroidBack(tester);
    expect(player.state.isMini, isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final initiallyOpen in [false, true]) {
    testWidgets('resizing during a queue drag restores open=$initiallyOpen',
        (tester) async {
      await pump(tester);
      final footer = find.byKey(const ValueKey('music-player-queue'));
      final header = find.byKey(const ValueKey('music-queue-drag-header'));
      if (initiallyOpen) await tap(tester, 'music-player-queue');
      final handle = initiallyOpen ? header : footer;
      final originalY = tester.getTopLeft(handle).dy;
      final drag = await tester.startGesture(tester.getCenter(handle));
      final direction = initiallyOpen ? 1.0 : -1.0;
      await drag.moveBy(Offset(0, direction * 40));
      await drag.moveBy(Offset(0, direction * 260));
      await tester.pump();
      expect(tester.getTopLeft(header).dy, isNot(closeTo(originalY, 2)));

      tester.view.physicalSize = const Size(960, 640);
      await tester.pumpAndSettle();
      expect(header, findsNothing);
      await drag.up();
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();

      expect(handle.hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(handle).dy, closeTo(originalY, 1));
      expect(find.byType(MusicQueue),
          initiallyOpen ? findsOneWidget : findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('phone queue contains keyboard focus above the browsing page',
      (tester) async {
    final browsingFocus = FocusNode(debugLabel: 'Covered Music search');
    addTearDown(browsingFocus.dispose);
    await pump(tester,
        child: Stack(children: [
          Center(child: TextField(focusNode: browsingFocus)),
          const MusicPlayer(),
        ]));
    await tap(tester, 'music-player-queue');
    await tester.pumpAndSettle();
    for (final key in [
      ...List.filled(32, LogicalKeyboardKey.tab),
      ...List.filled(12, LogicalKeyboardKey.arrowDown),
      ...List.filled(12, LogicalKeyboardKey.arrowUp),
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      expect(browsingFocus.hasFocus, isFalse,
          reason: 'Queue traversal must not focus the covered search field');
    }
    await pressAndroidBack(tester);
    expect(find.byType(MusicQueue), findsNothing);
    final queueButton = tester
        .widget<TextButton>(find.byKey(const ValueKey('music-player-queue')));
    expect(queueButton.focusNode!.hasFocus, isTrue);
    final sound = find.byKey(const ValueKey('music-player-sound'));
    final soundIcon = find.descendant(of: sound, matching: find.byType(Icon));
    final soundFocus = Focus.of(tester.element(soundIcon));
    for (var index = 0; index < 24 && !soundFocus.hasFocus; index++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(soundFocus.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-sound-scroll')), findsOneWidget,
        reason: 'Closing the queue restores access to the Sound modal');
    expect(tester.takeException(), isNull);
  });

  testWidgets('queue marks only the requested copy before its decoder is ready',
      (tester) async {
    final file = DownloadedVideo(
        videoId: song.videoId,
        profileId: db.profileId,
        title: song.title!,
        lengthSeconds: song.lengthSeconds!,
        musicMetadata: song.musicMetadata,
        quality: 'audio',
        audioOnly: true,
        downloadComplete: true);
    final songs = assignDownloadedQueueIds([file, file, file]);
    final ids = songs.map(playbackQueueId).toList();
    final held = HeldMusicPreparer();
    player.manualMusicPreparer = held;
    await player.seed(player.state.copyWith(
        videos: [],
        currentlyPlaying: null,
        offlineVideos: songs,
        offlineCurrentlyPlaying: songs.first,
        playQueue: ListQueue.of(ids.skip(1)),
        isPlaying: true));
    await pump(tester, child: const MusicQueue());
    Finder row(String id) => find.byKey(ValueKey('music-queue-$id'));
    Finder loading(String id) => find.descendant(
        of: row(id), matching: find.byType(CircularProgressIndicator));
    final currentHandle = find.byKey(ValueKey('music-queue-drag-${ids.first}'));
    expect(currentHandle.hitTestable(), findsOneWidget);

    await tester.tap(row(ids[1]));
    await tester.pump();
    expect(currentHandle, findsNothing);
    expect(loading(ids.first), findsNothing);
    expect(loading(ids[1]), findsOneWidget);
    expect(loading(ids.last), findsNothing);
    final firstRequest = held.requests[ids[1]]!;
    await tester.tap(row(ids[1]));
    await tester.pump();
    expect(held.requests[ids[1]], same(firstRequest));
    await tester.tap(row(ids.last));
    await tester.pump();
    expect(loading(ids[1]), findsNothing);
    expect(loading(ids.last), findsOneWidget);
    firstRequest.complete(true);
    await tester.pump();
    expect(player.state.currentQueueId, ids.first);
    expect(player.state.isPlaying, isTrue);
    expect(loading(ids.last), findsOneWidget);
    held.requests[ids.last]!.complete(false);
    await tester.pump();
    expect(loading(ids.last), findsNothing);
    expect(currentHandle.hitTestable(), findsOneWidget);
    final retry =
        find.descendant(of: row(ids.last), matching: find.byTooltip('Retry'));
    expect(retry, findsOneWidget);
    expect(find.byTooltip('Retry'), findsOneWidget);
    await tester.tap(retry);
    await tester.pump();
    expect(loading(ids.last), findsOneWidget);
    expect(loading(ids[1]), findsNothing);
    held.requests[ids.last]!.complete(false);
    await tester.pump();
    expect(player.state.currentQueueId, ids.first);
  });

  testWidgets('queue lock and selection keep duplicate occurrences independent',
      (tester) async {
    final songs = assignPlaybackQueueIds([song, song, next, song]);
    await player.seed(player.state.copyWith(
      videos: songs,
      currentlyPlaying: songs.first,
      playQueue: ListQueue.of(songs.skip(1).map(playbackQueueId)),
    ));
    await pump(tester);
    await tap(tester, 'music-player-queue');
    final duplicateId = playbackQueueId(songs[1]);
    final otherDuplicateId = playbackQueueId(songs.last);
    final activeId = playbackQueueId(songs.first);
    final drag = find.byKey(ValueKey('music-queue-drag-$duplicateId'));
    expect(drag, findsOneWidget);
    await tap(tester, 'music-queue-lock');
    expect(drag, findsNothing);
    expect(find.text('Queue editing locked'), findsOneWidget);
    await tap(tester, 'music-queue-lock');
    expect(drag, findsOneWidget);
    expect(find.text('Queue editing locked'), findsNothing);

    final duplicateRow = find.byKey(ValueKey('music-queue-$duplicateId'));
    await tester.drag(duplicateRow, const Offset(340, 0));
    await tester.pumpAndSettle();
    await tester.drag(duplicateRow, const Offset(-340, 0));
    await tester.pumpAndSettle();
    expect(
        player.state.videos.map(playbackQueueId), songs.map(playbackQueueId));
    expect(
        find.byKey(ValueKey('music-queue-select-$duplicateId')), findsNothing);

    final holding = await tester.startGesture(
      tester.getCenter(duplicateRow),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 600));
    await holding.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-song-play')), findsOneWidget);
    expect(
        find.byKey(ValueKey('music-queue-select-$duplicateId')), findsNothing);
    await pressAndroidBack(tester);
    await startQueueSelection(tester, duplicateRow);
    bool checked(String id) => tester
        .widget<Checkbox>(find.byKey(ValueKey('music-queue-select-$id')))
        .value!;
    expect(checked(duplicateId), isTrue);
    expect(checked(activeId), isFalse);
    final otherCheckbox =
        find.byKey(ValueKey('music-queue-select-$otherDuplicateId'));
    await tester.ensureVisible(otherCheckbox);
    await tester.tap(otherCheckbox);
    await tester.pumpAndSettle();
    expect(checked(otherDuplicateId), isTrue);
    await tap(tester, 'music-queue-$activeId');
    expect(find.text('3 selected'), findsOneWidget);
    final position = player.state.position;
    final command = player.state.mediaCommand;

    Future<void> promptRemoval() async {
      await tap(tester, 'music-queue-selection-menu');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove selected from queue'));
      await tester.pumpAndSettle();
      expect(find.text('Remove 2 songs from the queue?'), findsOneWidget);
    }

    await promptRemoval();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('3 selected'), findsOneWidget);
    expect(
        player.state.videos.map(playbackQueueId), songs.map(playbackQueueId));

    await promptRemoval();
    await tester.tap(find.widgetWithText(TextButton, 'Remove from queue'));
    await tester.pumpAndSettle();
    expect(player.state.videos.map(playbackQueueId), [activeId, next.videoId]);
    expect(player.state.currentQueueId, activeId);
    expect(player.state.position, position);
    expect(player.state.mediaCommand, command);
    expect(find.text('Removed 2 songs from queue'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Undo'));
    await tester.pumpAndSettle();
    expect(
        player.state.videos.map(playbackQueueId), songs.map(playbackQueueId));
    expect(player.state.playQueue, songs.skip(1).map(playbackQueueId));
    expect(player.state.currentQueueId, activeId);

    await tap(tester, 'music-queue-menu-$duplicateId');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from queue'));
    await tester.pumpAndSettle();
    expect(find.text('Removed 1 song from queue'), findsOneWidget);
    await tester.pump(MusicQueueRemovalUndo.duration);
    expect(find.widgetWithText(TextButton, 'Undo'), findsNothing);
    expect(player.state.videos.map(playbackQueueId),
        [activeId, next.videoId, otherDuplicateId]);
  });

  testWidgets('queue removal confirmation rejects a reused occurrence ID',
      (tester) async {
    final songs = assignPlaybackQueueIds([song, next, next]);
    await player.seed(player.state.copyWith(
      videos: songs,
      currentlyPlaying: songs.first,
      playQueue: ListQueue.of(songs.skip(1).map(playbackQueueId)),
    ));
    await pump(tester);
    await tap(tester, 'music-player-queue');
    final selected = songs.last;
    final id = playbackQueueId(selected);
    await startQueueSelection(tester, find.byKey(ValueKey('music-queue-$id')));
    await tester.pumpAndSettle();
    await tap(tester, 'music-queue-selection-menu');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove selected from queue'));
    await tester.pumpAndSettle();
    expect(find.text('Remove 1 song from the queue?'), findsOneWidget);

    // Emit both changes before the queue has a chance to paint a missing row.
    expect(player.removeInactiveQueueOccurrences({id}), isNotNull);
    player.enqueueQueueCopies([selected.copyWith()], next: false);
    final replacement = player.state.videos.last;
    expect(playbackQueueId(replacement), id);
    expect(replacement, isNot(same(selected)));
    final position = player.state.position;
    await tester.tap(find.widgetWithText(TextButton, 'Remove from queue'));
    await tester.pumpAndSettle();

    expect(player.state.videos.last, same(replacement));
    expect(
        player.state.videos.map(playbackQueueId), songs.map(playbackQueueId));
    expect(player.state.currentQueueId, playbackQueueId(songs.first));
    expect(player.state.position, position);
    expect(find.text('0 selected'), findsOneWidget);
  });

  testWidgets('queue row menu can select an occurrence with the keyboard',
      (tester) async {
    await pump(tester, child: const MusicQueue(television: true));
    final menu = find.byKey(ValueKey('music-queue-menu-${next.videoId}'));
    final icon = find.descendant(of: menu, matching: find.byType(Icon));
    Focus.of(tester.element(icon)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    final select = find.text('Select song');
    expect(select, findsOneWidget);
    final selectFocus = Focus.of(tester.element(select));
    if (!selectFocus.hasFocus) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
    }
    expect(selectFocus.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    expect(
        tester
            .widget<Checkbox>(
                find.byKey(ValueKey('music-queue-select-${next.videoId}')))
            .value,
        isTrue);
    expect(player.state.currentQueueId, song.videoId);
    expect(
        tester
            .widget<IconButton>(
                find.byKey(const ValueKey('music-queue-selection-cancel')))
            .focusNode!
            .hasFocus,
        isTrue);
    await pressAndroidBack(tester);
    expect(find.text('1 selected'), findsNothing);
    expect(
        tester
            .widget<IconButton>(
                find.byKey(const ValueKey('music-queue-select-mode')))
            .focusNode!
            .hasFocus,
        isTrue);
  });

  testWidgets(
    'queue distinguishes buffered openings and offline songs and retries failures',
    (tester) async {
      await pump(tester, child: const MusicQueue());
      expect(player.prepareRequests, 0);
      await tester.tap(find.text('Prepare upcoming songs'));
      expect(player.prepareRequests, 1);
      final row = find.byKey(ValueKey('music-queue-${next.videoId}'));
      for (final entry in {
        MusicPreparationStatus.buffered: 'Start buffered',
        MusicPreparationStatus.offline: 'Available offline',
        MusicPreparationStatus.waitingForInstance:
            'Waiting for the instance to allow another attempt',
        MusicPreparationStatus.failed: 'Preparation failed',
        MusicPreparationStatus.openingFailed:
            'Couldn’t buffer the start of this song',
      }.entries) {
        player.preparation.value = {next.videoId: entry.key};
        await tester.pump();
        expect(
          find.descendant(of: row, matching: find.textContaining(entry.value)),
          findsOneWidget,
        );
      }
      await tester.tap(
        find.byKey(ValueKey('music-queue-menu-${next.videoId}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Retry preparation'));
      await tester.pumpAndSettle();
      expect(player.preparationRetries, [next.videoId]);
      expect(player.prepareRequests, 1);
      player.preparation.value = {
        next.videoId: MusicPreparationStatus.preparing,
      };
      await tester.pump();
      expect(
        tester
            .widget<TextButton>(
              find.byKey(const ValueKey('music-queue-prepare')),
            )
            .onPressed,
        isNull,
      );
    },
  );

  for (final control in ['inline', 'queue options', 'manual Next']) {
    testWidgets('$control handles an initially failed queue opening',
        (tester) async {
      final catalog = _QueuePreparationService();
      final previousService = service;
      service = catalog;
      const proxy = MethodChannel('videre/proxy');
      final messenger = tester.binding.defaultBinaryMessenger;
      const profileServer = Server(url: 'https://inv.example', inUse: true);
      const musicServer = Server(id: 'music', url: 'https://music.example');
      final separateAccount = control == 'queue options';
      final owner = separateAccount ? musicServer : profileServer;
      final probes = <String>[];
      messenger.setMockMethodCallHandler(proxy, (call) async {
        if (call.method == 'musicOpening') {
          probes.add(call.arguments['accountId'] as String);
          return 'missing';
        }
        if (call.method == 'warmMusicOpening') {
          probes.add(call.arguments['playbackCache']['accountId'] as String);
          return 'missing';
        }
        throw MissingPluginException();
      });
      addTearDown(() {
        service = previousService;
        messenger.setMockMethodCallHandler(proxy, null);
      });

      final policy = MusicPrefetchNetworkPolicy.instance;
      final previousAdmission = policy.value;
      policy.value = MusicPrefetchAdmission.allowed;
      addTearDown(() => policy.value = previousAdmission);
      void standbyChanged(List<IdedVideo> _) {}

      Future<void> until(bool Function() condition) async {
        await Future.doWhile(() async {
          if (condition()) return false;
          await Future<void>.delayed(const Duration(milliseconds: 2));
          return true;
        }).timeout(const Duration(seconds: 3));
      }

      final queuePlayer = (await tester.runAsync(() async {
        await db.upsertServer(profileServer);
        if (separateAccount) {
          await db.upsertServer(musicServer);
          await InstanceActivityPreferences.save(
              db,
              InstanceActivity.music,
              InstanceActivityPreference(
                  primaryChoice:
                      InstanceActivityPreferences.choiceId(musicServer)));
        }
        await app.initState();
        await settings.setMusicQueuePrefetchCount(1);
        final queuePlayer = TestPlayerCubit(PlayerState.init(null), settings);
        queuePlayer.audioSession = await AudioSession.instance;
        app_main.mediaHandler = MediaHandler(queuePlayer);
        var buffered = false;
        String? expiredUrl;
        queuePlayer.awaitMusicStandby = (entry) async {
          // The first successful metadata response carries an expired stream
          // URL. Retrying the same URL cannot produce buffered bytes.
          final url = (entry as Video).adaptiveFormats!.single.url;
          expect(Uri.parse(url).origin, owner.url);
          expiredUrl ??= url;
          return buffered = url != expiredUrl;
        };
        queuePlayer.isMusicStandbyBuffered = (_) => buffered;
        queuePlayer.addAdjacentMusicListener(standbyChanged);
        await queuePlayer.playVideo([
          song.copyWith(
            playbackConnection: BackendPlayback(profileServer),
            adaptiveFormats: const [],
            formatStreams: const [],
          ),
          next.copyWith(isListed: true),
          next.copyWith(videoId: 'distant'),
        ], audio: true);
        queuePlayer.setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.play));
        queuePlayer.setMusicOpeningPlaybackReady(true);
        // A play command alone does not release foreground priority. Model the
        // decoder confirming that this particular song has started.
        expect(catalog.speculative, isEmpty);
        queuePlayer.confirmMusicStartup(queuePlayer.state.currentlyPlaying!,
            generation: queuePlayer.backendPlaybackGeneration);
        return queuePlayer;
      }))!;
      addTearDown(queuePlayer.close);

      final statuses = queuePlayer.musicQueuePreparationStatuses;
      MusicPreparationStatus? status() => statuses.value[next.videoId];
      await tester.runAsync(
          () => until(() => status() == MusicPreparationStatus.failed));
      expect(catalog.speculative, [next.videoId]);
      expect(catalog.foreground, isEmpty);
      expect(queuePlayer.state.currentQueueId, song.videoId);
      expect(queuePlayer.state.playQueue, [next.videoId, 'distant']);
      if (control == 'manual Next') {
        await tester.runAsync(() async {
          queuePlayer.playNext();
          await until(() => queuePlayer.state.currentQueueId == next.videoId);
        });
        expect(catalog.foreground, [next.videoId]);
        return;
      }

      final compact = control == 'queue options';
      await pump(tester,
          child: const MusicQueue(),
          size: Size(compact ? 330 : 390, 844),
          queuePlayer: queuePlayer);
      final prepare = find.byKey(const ValueKey('music-queue-prepare'));
      Future<void> pressPrepare() async {
        if (compact) {
          expect(prepare, findsNothing);
          await tester.tap(find.byKey(const ValueKey('music-queue-options')));
          await tester.pumpAndSettle();
          expect(tester.widget<ListTile>(prepare).enabled, isTrue);
        } else {
          expect(tester.widget<TextButton>(prepare).onPressed, isNotNull);
        }
        await tester.runAsync(() async {
          final finished = Completer<void>();
          var preparing = false;
          void check() {
            if (status() == MusicPreparationStatus.preparing) {
              preparing = true;
            } else if (preparing && !finished.isCompleted) {
              finished.complete();
            }
          }

          statuses.addListener(check);
          try {
            await tester.tap(prepare);
            await finished.future.timeout(const Duration(seconds: 3));
          } finally {
            statuses.removeListener(check);
          }
        });
        await tester.pumpAndSettle();
      }

      await pressPrepare();
      expect(catalog.speculative, [next.videoId, next.videoId]);
      expect(status(), MusicPreparationStatus.failed);
      catalog.openingAvailable = true;
      await pressPrepare();
      expect(status(), MusicPreparationStatus.openingFailed);
      await pressPrepare();
      expect(status(), MusicPreparationStatus.buffered);
      await pressPrepare();
      expect(status(), MusicPreparationStatus.buffered);
      expect(catalog.speculative, List.filled(4, next.videoId));
      expect(catalog.preparationAccounts, List.filled(4, owner.accountId));
      expect(probes, isNotEmpty);
      expect(probes, everyElement(owner.accountId));
      expect(catalog.foreground, isEmpty);
      expect(statuses.value.keys, [next.videoId]);
      expect(queuePlayer.state.currentQueueId, song.videoId);
      expect(queuePlayer.state.playQueue, [next.videoId, 'distant']);
    });
  }

  testWidgets('changing the queue source clears selected occurrences', (
    tester,
  ) async {
    await pump(tester, child: const MusicQueue());
    await startQueueSelection(
        tester, find.byKey(ValueKey('music-queue-${song.videoId}')));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);

    final offline = DownloadedVideo(
        videoId: song.videoId,
        title: song.title!,
        lengthSeconds: song.lengthSeconds!,
        quality: 'audio',
        downloadComplete: true,
        audioOnly: true,
        musicMetadata: song.musicMetadata);
    await player.seed(player.state.copyWith(
        videos: [],
        currentlyPlaying: null,
        offlineVideos: [offline],
        offlineCurrentlyPlaying: offline,
        playQueue: ListQueue<String>()));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsNothing);
    expect(find.byKey(ValueKey('music-queue-select-${song.videoId}')),
        findsNothing);
    expect(find.byKey(ValueKey('music-queue-${song.videoId}')), findsOneWidget);
  });

  testWidgets('full player can skip while a mix is loading', (tester) async {
    final seed = song.copyWith(
        videoId: 'MixSeed0001', formatStreams: [], adaptiveFormats: []);
    final candidates = Completer<List<MusicTrack>>();
    addTearDown(() {
      if (!candidates.isCompleted) candidates.complete(const []);
    });
    await tester.runAsync(() async {
      const server = Server(url: 'https://instance.example');
      await db.upsertServer(server);
      await db.useServer(server);
      await db.saveSetting(
          SettingsValue(SponsorSegmentType.sponsor.settingsName(), 'false'));
      player.audioSession = await AudioSession.instance;
      player.transportZone = Zone.current;
      expect(
          await player.playMusicMix(seed,
              queueTitle: 'Mix from Song',
              loadCandidates: (_) => candidates.future,
              isCurrent: () => true),
          isTrue);
    });
    expect(player.state.currentQueueId, seed.videoId);
    expect(player.state.playQueue, isEmpty);
    expect(player.playlistComplete, isFalse);

    await pump(tester);
    final nextButton = find.byKey(const ValueKey('music-player-next'));
    final previousButton = find.byKey(const ValueKey('music-player-previous'));
    expect(tester.widget<IconButton>(nextButton).onPressed, isNotNull);
    expect(tester.widget<IconButton>(previousButton).onPressed, isNull);
    await tap(tester, 'music-player-next');
    expect(player.nextCalls, 1);
    expect(player.state.currentQueueId, seed.videoId);

    await tester.runAsync(() async {
      candidates.complete(const []);
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();
    expect(player.playlistComplete, isTrue);
    expect(tester.widget<IconButton>(nextButton).onPressed, isNull);
    expect(player.state.currentQueueId, seed.videoId);
  });

  testWidgets('long-pressing next seeks without changing tracks',
      (tester) async {
    await pump(tester);
    final nextButton = find.byKey(const ValueKey('music-player-next'));
    await tester.ensureVisible(nextButton);
    await tester.longPress(nextButton);
    expect(player.sought, Duration(seconds: 30 + settings.state.skipStep));
    expect(player.nextCalls, 0);
    expect(player.state.currentQueueId, playbackQueueId(song));
  });

  testWidgets(
      'full-player cover seeks use the configured step and clamp within the song',
      (tester) async {
    // Each seek checkpoints to SQLite while the test advances the frame clock.
    player.seekZone = await tester.runAsync(() async => Zone.current);
    await settings.saveSetting(SettingsValue(skipStepSettingName, '15'));
    await settings.saveSetting(
        SettingsValue(musicArtworkDoubleTapSeekSettingName, 'true'));
    final short = song.copyWith(lengthSeconds: 40);
    await player.seed(
        player.state.copyWith(videos: [short, next], currentlyPlaying: short));
    await pump(tester);
    final cover =
        tester.getRect(find.byKey(const ValueKey('music-player-artwork')));
    final right = Offset(cover.right - 2, cover.center.dy);
    final left = Offset(cover.left + 2, cover.center.dy);
    Future<void> doubleTap(Offset point) async {
      await tester.tapAt(point);
      await tester.pump(kDoubleTapMinTime + const Duration(milliseconds: 10));
      await tester.tapAt(point);
      await tester.pump(kDoubleTapTimeout);
    }

    await doubleTap(right);
    expect(player.sought, const Duration(seconds: 40));
    await doubleTap(left);
    expect(player.sought, const Duration(seconds: 25));
    await doubleTap(left);
    expect(player.sought, const Duration(seconds: 10));
    await doubleTap(left);
    expect(player.sought, Duration.zero);
    expect(player.state.currentQueueId, playbackQueueId(song));
    expect(player.state.isPlaying, isFalse);
    expect(player.nextCalls, 0);
    expect(player.previousCalls, 0);
  });

  testWidgets(
      'music controls use shared transport seek shuffle repeat and queue',
      (tester) async {
    await pump(tester);
    await tap(tester, 'music-player-play');
    expect(player.state.mediaCommand!.type, MediaCommandType.play);
    await tap(tester, 'music-player-next');
    await tap(tester, 'music-player-previous');
    expect(player.nextCalls, 1);
    expect(player.previousCalls, 1);

    final slider = tester
        .widget<Slider>(find.byKey(const ValueKey('music-player-progress')));
    slider.onChanged!(45000);
    slider.onChangeEnd!(45000);
    await tester.pump();
    expect(player.sought, const Duration(seconds: 45));
    final shuffleButton = find.byKey(const ValueKey('music-player-shuffle'));
    await tester.ensureVisible(shuffleButton);
    await tester.pump();
    await tester.runAsync(() async {
      final committed =
          settings.stream.firstWhere((state) => state.playerShuffleMode);
      await tester.tap(shuffleButton);
      expect(player.musicQueueShuffled, isTrue);
      await committed.timeout(const Duration(seconds: 5));
    });
    await tester.pump();
    expect(settings.state.playerShuffleMode, isTrue);
    final repeatButton = find.byKey(const ValueKey('music-player-repeat'));
    await tester.ensureVisible(repeatButton);
    await tester.pump();
    await tester.runAsync(() async {
      final committed = settings.stream.firstWhere(
          (state) => state.playerRepeatMode == PlayerRepeat.repeatAll);
      await tester.tap(repeatButton);
      await committed.timeout(const Duration(seconds: 5));
    });
    await tester.pump();
    expect(settings.state.playerRepeatMode, PlayerRepeat.repeatAll);
    expect(db.getSettings(playerRepeat)?.value,
        PlayerRepeat.repeatAll.index.toString());
    await tap(tester, 'music-player-queue');
    expect(find.byType(MusicQueue), findsOneWidget);
    await tap(tester, 'music-player-close-queue');
    expect(find.byKey(const ValueKey('music-player-title')), findsOneWidget);
  });

  testWidgets('expanded phone and tablet music avoid video information tabs',
      (tester) async {
    for (final widget in [
      const ExpandedPlayer(),
      const TabletExpandedPlayer()
    ]) {
      await pump(tester, child: widget);
      expect(find.byType(MusicPlayer), findsOneWidget);
      expect(find.byType(VideoInfo), findsNothing);
      expect(find.byType(NavigationBar), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('unknown duration and live music cannot seek to a fabricated end',
      (tester) async {
    await tester.runAsync(() => setLrclibEnabled(true));
    await settings.saveSetting(
        SettingsValue(musicArtworkDoubleTapSeekSettingName, 'true'));
    for (final track in [
      song.copyWith(lengthSeconds: null),
      song.copyWith(liveNow: true)
    ]) {
      await player.seed(player.state.copyWith(currentlyPlaying: track));
      await pump(tester,
          child: MusicPlayer(
              lyricsLoader: (_, __, ___) async => const MusicLyrics.synced(
                  [(start: Duration(seconds: 10), text: 'Fixture line')])));
      final slider = tester
          .widget<Slider>(find.byKey(const ValueKey('music-player-progress')));
      expect(slider.onChanged, isNull);
      expect(slider.onChangeEnd, isNull);
      expect(slider.value.isFinite, isTrue);
      final bounds =
          tester.getRect(find.byKey(const ValueKey('music-player-artwork')));
      final edge = bounds.center + Offset(bounds.width / 4, 0);
      await tester.tapAt(edge);
      expect(player.state.mediaCommand?.type, MediaCommandType.play);
      await tester.pump(kDoubleTapMinTime + const Duration(milliseconds: 10));
      await tester.tapAt(edge);
      await tester.pump(kDoubleTapTimeout);
      expect(player.sought, isNull);
      await tap(tester, 'music-player-lyrics');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('music-lyrics-lines')), findsNothing);
      expect(find.text('Fixture line'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Fixture line'), findsNothing);
      await tester.tap(find.text('Fixture line'));
      expect(player.sought, isNull);
      await pressAndroidBack(tester);
      expect(tester.takeException(), isNull);
    }
  });

  for (final mini in [false, true]) {
    testWidgets(
        '${mini ? "Mini player" : "Artwork"} swipes immediately show the selected song while audio focus is pending',
        (tester) async {
      final following = mini
          ? next
          : const MusicTrack(
                  videoId: 'next',
                  title: 'Next',
                  artists: ['Next artist'],
                  artistLinks: [
                    MusicArtist(
                        id: 'UC0123456789012345678901', name: 'Next artist'),
                  ],
                  albumTitle: 'Next album',
                  albumPlaylistId: 'OLAK5uy_next')
              .toVideo();
      final last = mini
          ? next.copyWith(
              videoId: 'third',
              musicMetadata:
                  const MusicMetadata(title: 'Third', artist: 'Singer'))
          : const MusicTrack(
                  videoId: 'third',
                  title: 'Third',
                  artists: ['Third artist'],
                  artistLinks: [
                    MusicArtist(
                        id: 'UCabcdefghijklmnopqrstuv', name: 'Third artist'),
                  ],
                  albumTitle: 'Third album',
                  albumPlaylistId: 'OLAK5uy_third')
              .toVideo();
      if (!mini) {
        const queueName = 'Opening test playlist';
        player.sourcePlaylist = PlaylistReference(
            kind: PlaylistSourceKind.local,
            playlistId: 'local:opening-test',
            displayTitle: queueName,
            profileId: db.profileId);
        player.queueTitle = queueName;
      }
      await player.seed(player.state.copyWith(
          videos: [song, following, last],
          playQueue: ListQueue.of([following.videoId, last.videoId]),
          isMini: mini));
      final audio = _PendingAudioFocus();
      player.audioSession = audio;
      player.transportZone = await tester.runAsync(() async => Zone.current);
      await pump(tester,
          child: mini
              ? const Align(
                  alignment: Alignment.bottomCenter, child: MusicMiniPlayer())
              : const MusicPlayer());
      final swipe = find
          .byKey(ValueKey(mini ? 'music-mini-expand' : 'music-player-artwork'));
      final center = tester.getCenter(swipe);
      final metadata = find.byKey(const ValueKey('music-player-metadata'));
      final source = find.byKey(const ValueKey('music-playing-source'));
      Finder label(String text) =>
          find.descendant(of: metadata, matching: find.text(text));
      void expectOpeningLabels(
          Video opening, String artist, String album, String oldArtist) {
        expect(playbackQueueId(player.openingMusicEntry!),
            playbackQueueId(opening));
        expect(label(artist), findsOneWidget);
        expect(label(album), findsOneWidget);
        expect(label(oldArtist), findsNothing);
        expect(label('Opening test playlist'), findsOneWidget);
        expect(source.hitTestable(), findsNothing);
        expect(find.bySemanticsLabel(artist), findsOneWidget);
      }

      Future<void> renderTransport() async {
        // Let the real player deliver its state stream before the first frame.
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
      }

      // There is no earlier occurrence at the beginning of the queue.
      final blocked = await tester.startGesture(center);
      await blocked.moveBy(const Offset(110, 0));
      await tester.pump();
      expect(tester.getCenter(swipe), center);
      await blocked.up();
      expect(player.previousCalls, 0);
      if (!mini) {
        final canceled = await tester.startGesture(center);
        await canceled.moveBy(const Offset(-110, 0));
        await tester.pump();
        expect(label('Song'), findsOneWidget);
        expect(label('Next artist'), findsNothing);
        expect(tester.widget<FadeTransition>(metadata).opacity.value, 1);
        await canceled.cancel();
        await tester.pumpAndSettle();
        expect(player.openingMusicEntry, isNull);
        expect(source.hitTestable(), findsOneWidget);
        expect(label('Song'), findsOneWidget);
      }

      // A short deliberate fling is enough. The selected artwork and text
      // must be centered in the first frame, before the old decoder changes.
      await tester.fling(swipe, const Offset(-50, 0), 1200);
      await renderTransport();
      expect(player.nextCalls, 1);
      expect(player.state.currentlyPlaying, song);
      expect(player.openingMusicEntry?.videoId, 'next');
      expect(find.text('Next'), findsOneWidget);
      expect(find.text('Song'), findsNothing);
      expect(tester.getCenter(swipe), center);
      if (mini) {
        final progress = tester.widget<LinearProgressIndicator>(
            find.byKey(const ValueKey('music-mini-progress')));
        expect(progress.value, isNull);
      } else {
        expectOpeningLabels(following, 'Next artist', 'Next album', 'Singer');
        expect(tester.widget<FadeTransition>(metadata).opacity.value,
            closeTo(0.78, 0.01));
        await tester.pump(const Duration(milliseconds: 45));
        expect(tester.widget<FadeTransition>(metadata).opacity.value,
            allOf(greaterThan(0.78), lessThan(1)));
        final progress = tester.widget<Slider>(
            find.byKey(const ValueKey('music-player-progress')));
        expect(progress.value, 0);
        expect(progress.onChanged, isNull);
        expect(
            find.byKey(const ValueKey('music-player-queue')), findsOneWidget);
      }
      await tester.drag(swipe, const Offset(-150, 0));
      await renderTransport();
      expect(find.text('Third'), findsOneWidget);
      if (!mini) {
        expectOpeningLabels(last, 'Third artist', 'Third album', 'Next artist');
        expect(find.bySemanticsLabel('Next artist'), findsNothing);
      }
      expect(tester.getCenter(swipe), center);
      await tester.drag(swipe, const Offset(-150, 0));
      await tester.pump();
      expect(player.nextCalls, 2);
      expect(find.text('Third'), findsOneWidget);
      await tester.drag(swipe, const Offset(150, 0));
      await renderTransport();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Next'), findsOneWidget);
      expect(tester.getCenter(swipe), center);
      expect(player.previousCalls, 1);
      expect(player.sought, isNull);
      expect(player.state.currentlyPlaying, song);
      if (!mini) {
        expectOpeningLabels(
            following, 'Next artist', 'Next album', 'Third artist');
        // The loading indicator keeps animating until the pending decoder opens.
        Future<void> finishMenuAnimation() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
        }

        expect(player.openingMusicEntry?.videoId, next.videoId);
        await tester.tap(find.byKey(const ValueKey('music-player-queue')));
        await finishMenuAnimation();
        for (final protected in [song, next]) {
          expect(
              find.byKey(
                  ValueKey('music-queue-drag-${playbackQueueId(protected)}')),
              findsNothing);
          await tap(tester, 'music-queue-menu-${playbackQueueId(protected)}');
          await finishMenuAnimation();
          expect(find.text('Save to playlist'), findsOneWidget);
          expect(find.text('Remove from queue'), findsNothing);
          expect(find.text('Move up'), findsNothing);
          expect(find.text('Move down'), findsNothing);
          Navigator.of(tester.element(find.text('Save to playlist'))).pop();
          await finishMenuAnimation();
        }
        await startQueueSelection(
            tester, find.byKey(ValueKey('music-queue-${song.videoId}')));
        await finishMenuAnimation();
        await tester.tap(find.byKey(ValueKey('music-queue-${next.videoId}')));
        await finishMenuAnimation();
        expect(find.text('2 selected'), findsOneWidget);
        await tap(tester, 'music-queue-selection-menu');
        await finishMenuAnimation();
        expect(find.text('Remove selected from queue'), findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        audio.activation.completeError(StateError('Audio focus interrupted'));
        await player.switching;
      });
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('held artwork swipe retires when a duplicate occurrence changes',
      (tester) async {
    const firstAlbum = 'OLAK5uy_first_duplicate';
    const secondAlbum = 'OLAK5uy_second_duplicate';
    final songs = assignPlaybackQueueIds([
      const MusicTrack(
        videoId: 'song',
        title: 'First copy',
        artists: ['First copy artist'],
        artistLinks: [
          MusicArtist(
              id: 'UC0123456789012345678901', name: 'First copy artist'),
        ],
        albumTitle: 'First copy album',
        albumPlaylistId: firstAlbum,
      ).toVideo(),
      const MusicTrack(
        videoId: 'song',
        title: 'Second copy',
        artists: ['Second copy artist'],
        artistLinks: [
          MusicArtist(
              id: 'UCabcdefghijklmnopqrstuv', name: 'Second copy artist'),
        ],
        albumTitle: 'Second copy album',
        albumPlaylistId: secondAlbum,
      ).toVideo(),
    ]);
    expect(songs.first.videoId, songs.last.videoId);
    expect(playbackQueueId(songs.first), isNot(playbackQueueId(songs.last)));
    final previousCatalog = musicCatalogService;
    final catalog = _ReleaseCatalog();
    musicCatalogService = catalog;
    addTearDown(() => musicCatalogService = previousCatalog);
    await player.seed(player.state.copyWith(
        videos: songs,
        currentlyPlaying: songs.first,
        playQueue: ListQueue.of([playbackQueueId(songs.last)])));
    await pump(tester);
    final metadata = find.byKey(const ValueKey('music-player-metadata'));
    final source = find.byKey(const ValueKey('music-playing-source'));
    Finder header(String text) =>
        find.descendant(of: metadata, matching: find.text(text));
    final oldArtist = tester
        .widget<TextButton>(
            find.widgetWithText(TextButton, 'First copy artist'))
        .onPressed!;
    expect(find.descendant(of: source, matching: find.text('First copy album')),
        findsOneWidget);
    final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('music-player-artwork'))));
    await gesture.moveBy(const Offset(-140, 0));
    await tester.pump();
    expect(header('First copy'), findsOneWidget);
    expect(header('Second copy'), findsNothing);
    await player.seed(player.state.copyWith(
        currentlyPlaying: songs.last, playQueue: ListQueue<String>()));
    await tester.pump();
    expect(header('First copy'), findsNothing);
    expect(find.bySemanticsLabel('First copy artist'), findsNothing);
    expect(header('Second copy'), findsOneWidget);
    expect(
        tester
            .widget<TextButton>(
                find.widgetWithText(TextButton, 'Second copy artist'))
            .onPressed,
        isNotNull);
    expect(
        find.descendant(of: source, matching: find.text('Second copy album')),
        findsOneWidget);
    oldArtist();
    await tester.pump();
    expect(tester.takeException(), isNull);
    await gesture.up();
    await tester.pump();
    expect(player.nextCalls, 0);
    expect(player.previousCalls, 0);
    await tester.ensureVisible(source);
    await tester.tap(source);
    await tester.pumpAndSettle();
    expect(catalog.releases, [secondAlbum]);
    await pressAndroidBack(tester);
    expect(player.state.currentQueueId, playbackQueueId(songs.last));

    final artistLabel = header('Second copy artist');
    final focus = Focus.of(tester.element(artistLabel));
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasPrimaryFocus, isTrue);
    final original = songs.last.musicMetadata!;
    final refreshed = songs.last.copyWith(
        musicMetadata: MusicMetadata(
      title: 'Second copy remaster',
      artist: original.artist,
      artistCredits: original.artistCredits,
      album: original.album,
      albumPlaylistId: original.albumPlaylistId,
    ));
    await player.seed(player.state.copyWith(currentlyPlaying: refreshed));
    await tester.pump();
    expect(header('Second copy remaster'), findsOneWidget);
    expect(tester.widget<FadeTransition>(metadata).opacity.value, 1);
    expect(Focus.of(tester.element(artistLabel)), same(focus));
    expect(focus.hasPrimaryFocus, isTrue);
  });

  testWidgets('queue menu moves an occurrence without changing the active song',
      (tester) async {
    final songs = assignPlaybackQueueIds([song, next, song]);
    await player.seed(player.state.copyWith(
        videos: songs,
        currentlyPlaying: songs.first,
        playQueue: ListQueue.of(songs.skip(1).map(playbackQueueId))));
    await pump(tester, size: const Size(1024, 720));
    await tester.tap(find
        .byKey(ValueKey('music-queue-menu-${playbackQueueId(songs.last)}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move up'));
    await tester.pumpAndSettle();
    expect(player.state.videos.map(playbackQueueId), [
      playbackQueueId(songs.first),
      playbackQueueId(songs.last),
      playbackQueueId(songs[1]),
    ]);
    expect(player.state.currentQueueId, playbackQueueId(songs.first));
    expect(player.state.currentlyPlaying, songs.first);
    expect(player.state.playQueue.toList(),
        [playbackQueueId(songs.last), playbackQueueId(songs[1])]);
    expect(player.sought, isNull);
  });

  testWidgets('queue row requests stay separate and can be removed',
      (tester) async {
    await player.seed(player.state.copyWith(
        currentlyPlaying: next, playQueue: ListQueue.of([song.videoId])));
    await pump(tester, size: const Size(1024, 720), child: const MusicQueue());
    final current = player.state.currentQueueId;
    final upcoming = player.state.playQueue.toList();
    await tester.runAsync(() => tester.tap(
        find.byKey(ValueKey('music-queue-menu-${playbackQueueId(song)}'))));
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(find.text('Add to requests')));
    await tester.pumpAndSettle();

    expect(player.state.currentQueueId, current);
    expect(player.state.playQueue.toList(), upcoming);
    expect(player.musicRequests.single.videoId, song.videoId);
    await tester.tap(find.byKey(const ValueKey('music-queue-requests')));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    expect(find.descendant(of: dialog, matching: find.text('Play requests')),
        findsOneWidget);
    final original = tester.widget(dialog);
    await player.seed(player.state.copyWith(
        position: const Duration(seconds: 31),
        bufferedPosition: const Duration(seconds: 60)));
    await tester.pump();
    expect(tester.widget(dialog), same(original));
    await tester.runAsync(() => tester.tap(
        find.byTooltip('Remove request for ${song.musicMetadata!.title}')));
    await tester.pumpAndSettle();
    expect(player.musicRequests, isEmpty);
    expect(find.text('No pending requests'), findsOneWidget);

    await tester.runAsync(() async => player.addMusicRequest(song));
    await tester.pumpAndSettle();
    expect(find.text('Play requests'), findsOneWidget);
    app.profileChanged('different-profile');
    await tester.pumpAndSettle();
    expect(find.text('Play requests'), findsNothing);
    expect(find.text('No pending requests'), findsOneWidget);
  });

  for (final (option, indexes) in [
    ('Title (A–Z)', [4, 5, 3, 2]),
    ('Title (Z–A)', [2, 5, 3, 4]),
    ('Artist (A–Z)', [2, 4, 5, 3]),
    ('Artist (Z–A)', [5, 3, 4, 2]),
  ]) {
    testWidgets('Sort upcoming applies $option in the shuffled queue',
        (tester) async {
      const zulu = Video(
          videoId: 'zulu',
          musicMetadata: MusicMetadata(title: 'Zulu', artist: 'Alpha'));
      const repeated = Video(
          videoId: 'repeat',
          musicMetadata: MusicMetadata(title: 'Beta', artist: 'Echo'));
      const alpha = Video(
          videoId: 'alpha',
          musicMetadata: MusicMetadata(title: 'Alpha', artist: 'Charlie'));
      final songs =
          assignPlaybackQueueIds([next, song, zulu, repeated, alpha, repeated]);
      final ids = songs.map(playbackQueueId).toList();
      await player.seed(player.state.copyWith(
          videos: songs,
          currentlyPlaying: songs[1],
          musicQueueShuffled: true,
          playedVideos: [ids.first],
          playQueue: ListQueue.of([ids[5], ids[2], ids[3], ids[4]])));
      final before = player.state;
      await pump(tester);
      await tap(tester, 'music-player-queue');
      expect(find.byTooltip('Sort upcoming').hitTestable(), findsOneWidget);
      await tap(tester, 'music-queue-sort-upcoming');
      await tester.pumpAndSettle();
      await tester.tap(find.text(option));
      await tester.pumpAndSettle();

      final expected = indexes.map((index) => ids[index]).toList();
      expect(player.state.playQueue, expected);
      expect(player.state.videos.map(playbackQueueId), ids);
      expect(player.state.playedVideos, before.playedVideos);
      expect(player.state.currentlyPlaying, same(before.currentlyPlaying));
      expect(player.state.position, before.position);
      expect(player.state.mediaCommand, same(before.mediaCommand));
      expect(player.musicQueueShuffled, isTrue);
      expect(settings.state.playerShuffleMode, isFalse);
      double rowY(String id) =>
          tester.getTopLeft(find.byKey(ValueKey('music-queue-$id'))).dy;
      final rowPositions = expected.map(rowY).toList();
      expect(rowPositions, [...rowPositions]..sort());
      expect(rowPositions.toSet(), hasLength(expected.length));
    });
  }

  testWidgets('Steer mix offers separate artist and familiarity choices',
      (tester) async {
    const tracks = [
      MusicTrack(
          videoId: 'MixTrack001', title: 'Unfamiliar', artists: ['Singer']),
      MusicTrack(videoId: 'MixTrack002', title: 'Saved', artists: ['Singer']),
    ];
    await tester.runAsync(() async {
      const server = Server(url: 'https://instance.example');
      await db.upsertServer(server);
      await db.useServer(server);
      await db.saveSetting(
          SettingsValue(SponsorSegmentType.sponsor.settingsName(), 'false'));
      player.audioSession = await AudioSession.instance;
      await MusicLibraryService.forProfile(db, db.profileId)
          .save(MusicLibraryEntry.song(tracks.last.toVideo()));
      final seed = song.copyWith(
          videoId: 'MixSeed0001', formatStreams: [], adaptiveFormats: []);
      expect(
          await player.playMusicMix(seed,
              queueTitle: 'Mix from Song',
              loadCandidates: (_) async => tracks,
              isCurrent: () => true),
          isTrue);
      if (player.state.playQueue.length != tracks.length) {
        await player.stream
            .firstWhere((state) => state.playQueue.length == tracks.length)
            .timeout(const Duration(seconds: 3));
      }
    });
    await pump(tester, child: const MusicQueue());

    Future<void> openSteering() async {
      final control = find.byKey(const ValueKey('music-queue-steer-mix'));
      expect(control.hitTestable(), findsOneWidget);
      await tester.runAsync(() => tester.tap(control));
      await tester.pumpAndSettle();
    }

    Finder choice(String label) => find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate(
              (widget) => widget is CheckedPopupMenuItem<Object?>),
        );
    bool isChecked(String label) =>
        tester.widget<CheckedPopupMenuItem<Object?>>(choice(label)).checked;
    Future<void> choose(String label) async {
      final item = choice(label);
      await revealSongAction(tester, item);
      // The choice can persist queue mutations to the real database.
      await tester.runAsync(() => tester.tap(item));
      await tester.pumpAndSettle();
    }

    await openSteering();
    expect(isChecked('Balanced'), isTrue);
    expect(isChecked('No preference'), isTrue);
    await choose('More from mix artists');
    await openSteering();
    expect(isChecked('More from mix artists'), isTrue);
    await choose('More familiar songs');
    expect(
        player.state.playQueue, tracks.reversed.map((track) => track.videoId));

    await openSteering();
    expect(isChecked('More from mix artists'), isTrue);
    expect(isChecked('More familiar songs'), isTrue);
    await choose('More discovery');
    expect(player.state.playQueue, tracks.map((track) => track.videoId));
  });

  testWidgets('Sort upcoming is reachable with large text on a narrow phone',
      (tester) async {
    final alpha = next.copyWith(
        videoId: 'alpha',
        musicMetadata: const MusicMetadata(title: 'Alpha', artist: 'Singer'));
    player.queueTitle = 'A very long name for a music playlist';
    await player.seed(player.state.copyWith(
        videos: [song, next, alpha],
        playQueue: ListQueue.of([next.videoId, alpha.videoId])));
    await pump(tester, size: const Size(320, 568), scale: 2);
    await tap(tester, 'music-player-queue');
    expect(find.text(player.queueTitle!), findsOneWidget);
    expect(find.byTooltip('Sort upcoming').hitTestable(), findsOneWidget);
    await tap(tester, 'music-queue-sort-upcoming');
    await tester.pumpAndSettle();
    final option = find.text('Title (A–Z)');
    expect(option.hitTestable(), findsOneWidget);
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(player.state.playQueue, [alpha.videoId, next.videoId]);
    await tap(tester, 'music-queue-lock');
    expect(find.text('Queue editing locked'), findsOneWidget);
    await tap(tester, 'music-queue-options');
    await tester.pumpAndSettle();
    final prepare = find.byKey(const ValueKey('music-queue-prepare'));
    expect(prepare.hitTestable(), findsOneWidget);
    await tester.tap(prepare);
    await tester.pumpAndSettle();
    expect(player.prepareRequests, 1);

    await tap(tester, 'music-queue-options');
    await tester.pumpAndSettle();
    final share = find.byKey(const ValueKey('music-queue-share'));
    await tester.ensureVisible(share);
    await tester.pumpAndSettle();
    expect(share.hitTestable(), findsOneWidget);
    expect(tester.widget<ListTile>(share).enabled, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Sort upcoming respects a queue lock applied while its menu is open',
      (tester) async {
    final songs = [
      song,
      next,
      next.copyWith(
          videoId: 'alpha',
          musicMetadata: const MusicMetadata(title: 'Alpha', artist: 'Singer'))
    ];
    final order = songs.skip(1).map(playbackQueueId).toList();
    await player.seed(
        player.state.copyWith(videos: songs, playQueue: ListQueue.of(order)));
    await pump(tester, child: const MusicQueue());
    await tap(tester, 'music-queue-sort-upcoming');
    await tester.pumpAndSettle();
    final option = find.text('Title (A–Z)');
    expect(option.hitTestable(), findsOneWidget);

    await settings.saveSetting(SettingsValue('music-queue-locked', 'true'));
    await tester.pumpAndSettle();
    if (option.hitTestable().evaluate().isNotEmpty) {
      await tester.tap(option);
      await tester.pumpAndSettle();
    }
    expect(player.state.playQueue, order);
    expect(find.text('Queue editing locked'), findsOneWidget);
    await tap(tester, 'music-queue-sort-upcoming');
    await tester.pumpAndSettle();
    expect(option, findsNothing);
    await tap(tester, 'music-queue-lock');
    await tap(tester, 'music-queue-sort-upcoming');
    await tester.pumpAndSettle();
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(player.state.playQueue, order.reversed);
  });

  testWidgets(
      'current and locked queue rows keep their playback and library actions',
      (tester) async {
    await tester.runAsync(() async => player.enqueueZone = Zone.current);
    await player.seed(player.state.copyWith(
        isPlaying: true,
        mediaEvent: const MediaEvent(state: MediaState.playing)));
    await pump(tester, child: const MusicQueue());
    final current = find.byTooltip('Queue actions for Song');
    expect(current.hitTestable(), findsOneWidget);
    await tester.tap(current);
    await tester.pumpAndSettle();
    expect(find.text('Play next'), findsOneWidget);
    expect(find.text('Add to queue'), findsOneWidget);
    expect(find.text('Save to playlist'), findsOneWidget);
    expect(find.text('Download audio'), findsOneWidget);
    expect(find.text('Remove from queue'), findsNothing);
    await tester.tap(find.text('Move down'));
    await tester.pumpAndSettle();
    expect(player.state.playedVideos, [playbackQueueId(next)]);
    expect(player.state.playQueue, isEmpty);
    await tester.tap(current);
    await tester.pumpAndSettle();
    expect(find.text('Remove from queue'), findsNothing);
    await tester.tap(find.text('Move up'));
    await tester.pumpAndSettle();
    expect(player.state.playedVideos, isEmpty);
    expect(player.state.playQueue, [playbackQueueId(next)]);
    await tester.tap(current);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pause'));
    await tester.pumpAndSettle();
    expect(player.state.mediaCommand?.type, MediaCommandType.pause);
    expect(player.state.currentQueueId, playbackQueueId(song));

    final upcoming = find.byTooltip('Queue actions for Next');
    await tester.tap(upcoming);
    await tester.pumpAndSettle();
    await settings.saveSetting(SettingsValue('music-queue-locked', 'true'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move up'));
    await tester.pumpAndSettle();
    expect(player.state.playQueue, [playbackQueueId(next)]);
    expect(player.state.playedVideos, isEmpty);

    expect(upcoming.hitTestable(), findsOneWidget);
    await tester.tap(upcoming);
    await tester.pumpAndSettle();
    expect(find.text('Play'), findsOneWidget);
    expect(find.text('Save to playlist'), findsOneWidget);
    expect(find.text('Move up'), findsNothing);
    expect(find.text('Move down'), findsNothing);
    expect(find.text('Remove from queue'), findsNothing);
    await tester.tap(find.text('Play next'));
    await tester.pumpAndSettle();
    final order = player.state.playQueue.toList();
    expect(order, hasLength(2));
    expect(order.last, playbackQueueId(next));
    expect(order.first, isNot(order.last));
    expect(
        player.state.videos
            .singleWhere((entry) => playbackQueueId(entry) == order.first)
            .videoId,
        next.videoId);
    expect(player.state.currentQueueId, playbackQueueId(song));
  });

  testWidgets('suggested occurrence can be saved and removed independently',
      (tester) async {
    final id = (await tester.runAsync(() {
      player.enqueueZone = Zone.current;
      return service.createPlayList('Trip songs', 'local');
    }))!;
    List<Video> membership() => service
        .getLocalPlaylists()
        .singleWhere((playlist) => playlist.playlistId == id)
        .videos;

    final suggested = markMusicQueueSuggestion(next);
    final suggestedId = playbackQueueId(suggested);
    await player.seed(player.state.copyWith(
        videos: [song, suggested, next],
        playQueue: ListQueue.of([suggestedId, playbackQueueId(next)])));
    final position = player.state.position;
    final command = player.state.mediaCommand;
    await pump(tester, child: const MusicQueue());

    final suggestedRow = find.byKey(ValueKey('music-queue-$suggestedId'));
    expect(
        find.descendant(
            of: suggestedRow, matching: find.text('Suggested • Singer')),
        findsOneWidget);
    expect(find.text('Suggested • Singer'), findsOneWidget);
    expect(membership(), isEmpty);

    await tap(tester, 'music-queue-menu-$suggestedId');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save to playlist'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Trip songs'));
      for (var i = 0; i < 100 && membership().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(membership().single.videoId, next.videoId);
    expect(isMusicQueueSuggestion(membership().single), isFalse);

    await tap(tester, 'music-queue-menu-$suggestedId');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Play next'));
    await tester.pumpAndSettle();
    final copy = player.state.playQueue.first;
    expect(copy, isNot(suggestedId));
    expect(copy, isNot(playbackQueueId(next)));
    expect(player.state.videos.where(isMusicQueueSuggestion), [suggested]);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();

    await tap(tester, 'music-queue-menu-$suggestedId');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from queue'));
    await tester.pumpAndSettle();
    expect(player.state.playQueue, [copy, playbackQueueId(next)]);
    expect(suggestedRow, findsNothing);
    expect(player.state.currentQueueId, playbackQueueId(song));
    expect(player.state.position, position);
    expect(player.state.mediaCommand, command);
    expect(membership().single.videoId, next.videoId);
  });

  testWidgets(
      'queue selection saves and copies nonadjacent songs in display order',
      (tester) async {
    final id = (await tester.runAsync(() {
      player.enqueueZone = Zone.current;
      return service.createPlayList('Queue selection list', 'local');
    }))!;
    List<Video> membership() => service
        .getLocalPlaylists()
        .singleWhere((playlist) => playlist.playlistId == id)
        .videos;
    final first = next.copyWith(videoId: 'first');
    final last = next.copyWith(videoId: 'last');
    final entries = [song, first, next, last];
    final upcoming = entries.skip(1).map(playbackQueueId).toList();
    await player.seed(player.state
        .copyWith(videos: entries, playQueue: ListQueue.of(upcoming)));
    final position = player.state.position;
    final command = player.state.mediaCommand;
    await pump(tester, child: const MusicQueue());

    Future<void> selectRows() async {
      await startQueueSelection(
          tester, find.byKey(ValueKey('music-queue-${last.videoId}')));
      await tester.pumpAndSettle();
      await tap(tester, 'music-queue-${first.videoId}');
      expect(find.text('2 selected'), findsOneWidget);
      await tap(tester, 'music-queue-${first.videoId}');
      expect(find.text('1 selected'), findsOneWidget);
      await tap(tester, 'music-queue-${first.videoId}');
      expect(find.text('2 selected'), findsOneWidget);
      expect(player.state.currentQueueId, song.videoId);
      await tap(tester, 'music-queue-selection-menu');
      await tester.pumpAndSettle();
    }

    await selectRows();
    await tester.tap(find.text('Save to playlist'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final destination = find.text('Queue selection list');
      await tester.tap(destination);
      // The storage write and the dialog's result complete on the real clock.
      for (var i = 0; i < 100 && destination.evaluate().isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(membership().map((entry) => entry.videoId),
        [first.videoId, last.videoId]);
    expect(find.text('2 selected'), findsNothing);

    await selectRows();
    await tester.tap(find.text('Add to queue'));
    await tester.pumpAndSettle();
    final order = player.state.playQueue.toList();
    expect(order.take(upcoming.length), upcoming);
    final appended = order.skip(upcoming.length);
    final byOccurrence = {
      for (final entry in player.state.videos)
        playbackQueueId(entry): entry.videoId,
    };
    expect(
        appended.map((id) => byOccurrence[id]), [first.videoId, last.videoId]);
    expect(player.state.currentQueueId, song.videoId);
    expect(player.state.position, position);
    expect(player.state.mediaCommand, command);

    await tap(tester, 'music-queue-${song.videoId}');
    expect(player.state.mediaCommand?.type, MediaCommandType.play);
  });

  testWidgets('queue saves device selections with durable playlist references',
      (tester) async {
    final tracks = await seedDeviceQueue(tester, allowPlaylistSave: true);
    final id = (await tester
        .runAsync(() => service.createPlayList('Device queue list', 'local')))!;
    List<Video> membership() => service
        .getLocalPlaylists()
        .singleWhere((playlist) => playlist.playlistId == id)
        .videos;
    final playing = player.state.offlineCurrentlyPlaying;
    await pump(tester, child: const MusicQueue());

    await startQueueSelection(
        tester, find.byKey(ValueKey('music-queue-${tracks.last.playbackId}')));
    await tester.pumpAndSettle();
    await tap(tester, 'music-queue-${tracks.first.playbackId}');
    await tap(tester, 'music-queue-selection-menu');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save to playlist'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final destination = find.text('Device queue list');
      await tester.tap(destination);
      // The storage write and the dialog's result complete on the real clock.
      for (var i = 0; i < 100 && destination.evaluate().isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();

    expect(membership().map((entry) => entry.videoId),
        tracks.map((track) => devicePlaylistVideo(track)!.videoId));
    expect(player.state.offlineCurrentlyPlaying, same(playing));
    expect(find.text('2 selected'), findsNothing);
  });

  testWidgets('saved queue menus copy each selected occurrence in place',
      (tester) async {
    final files = [
      for (final track in [song, next])
        DownloadedVideo(
            videoId: track.videoId,
            title: track.title!,
            lengthSeconds: track.lengthSeconds!,
            quality: 'audio',
            downloadComplete: true,
            audioOnly: true,
            musicMetadata: track.musicMetadata),
    ];
    await tester.runAsync(() async {
      player.enqueueZone = Zone.current;
      for (final file in files) {
        await db.upsertDownload(file);
      }
    });
    await player.seed(player.state.copyWith(
        videos: [],
        currentlyPlaying: null,
        offlineVideos: files,
        offlineCurrentlyPlaying: files.first,
        playQueue: ListQueue.of([next.videoId])));
    final position = player.state.position;
    final command = player.state.mediaCommand;
    await pump(tester, child: const MusicQueue());
    await tap(tester, 'music-queue-menu-${song.videoId}');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Play next'));
    await tester.pumpAndSettle();
    final firstCopy = player.state.playQueue.first;
    expect(firstCopy, isNot(song.videoId));
    expect(player.state.playQueue, [firstCopy, next.videoId]);

    // Queue persistence emits from the real clock. Deliver its Bloc stream
    // notification before rendering and selecting the new row.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    await startQueueSelection(
        tester, find.byKey(ValueKey('music-queue-$firstCopy')));
    await tester.pumpAndSettle();
    await tap(tester, 'music-queue-${song.videoId}');
    await tap(tester, 'music-queue-selection-menu');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add to queue'));
    await tester.pumpAndSettle();

    final queue = player.state.offlineVideos;
    expect(queue.map((file) => file.videoId),
        [song.videoId, song.videoId, next.videoId, song.videoId, song.videoId]);
    expect(queue.map(playbackQueueId).toSet(), hasLength(queue.length));
    expect(player.state.playQueue, queue.skip(1).map(playbackQueueId));
    expect(player.state.offlineCurrentlyPlaying, same(files.first));
    expect(player.state.position, position);
    expect(player.state.mediaCommand, same(command));
  });

  testWidgets(
      'queue copies the pinned occurrence when the same song also streams',
      (tester) async {
    final file = DownloadedVideo(
        videoId: song.videoId,
        title: song.title!,
        lengthSeconds: 180,
        quality: 'audio',
        audioOnly: true,
        downloadComplete: true,
        musicMetadata: song.musicMetadata);
    await tester.runAsync(() async {
      player.enqueueZone = Zone.current;
      await db.upsertDownload(file);
    });
    final pin = musicDownloadFingerprint(file);
    final entries = assignPlaybackQueueIds(
        [song, song.copyWith(explicitMusicDownload: pin)]);
    final pinnedId = playbackQueueId(entries.last);
    await player.seed(player.state.copyWith(
        videos: entries,
        currentlyPlaying: entries.first,
        playQueue: ListQueue.of([pinnedId])));
    await pump(tester, child: const MusicQueue());
    await tap(tester, 'music-queue-menu-$pinnedId');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Play next'));
    await tester.pumpAndSettle();
    final copyId = player.state.playQueue.first;
    final copy = player.state.videos
        .singleWhere((video) => playbackQueueId(video) == copyId);
    expect(copyId, isNot(pinnedId));
    expect(copy.explicitMusicDownload, pin);
    expect(player.state.currentlyPlaying?.explicitMusicDownload, isNull);
  });

  for (final deviceFirst in [true, false]) {
    testWidgets(
        'mixed offline queue plays and copies both sources (device first: $deviceFirst)',
        (tester) async {
      await seedDeviceQueue(tester);
      final device = player.state.offlineVideos.first;
      final saved = DownloadedVideo(
          videoId: next.videoId,
          title: next.title!,
          musicMetadata: next.musicMetadata,
          lengthSeconds: 150,
          quality: 'audio',
          audioOnly: true,
          downloadComplete: true);
      await tester.runAsync(() => db.upsertDownload(saved));
      final entries = deviceFirst ? [device, saved] : [saved, device];
      await player.seed(player.state.copyWith(
          offlineVideos: entries,
          offlineCurrentlyPlaying: entries.first,
          playQueue: ListQueue.of([playbackQueueId(entries.last)])));
      await pump(tester,
          child: RepositoryProvider<MusicArtworkCache>.value(
              value: _OfflineArtworkCache(), child: const MusicQueue()));
      Future<void> openMenu() async {
        await startQueueSelection(
            tester,
            find.byKey(
                ValueKey('music-queue-${playbackQueueId(entries.last)}')));
        await tester.pumpAndSettle();
        await tap(tester, 'music-queue-${playbackQueueId(entries.first)}');
        await tap(tester, 'music-queue-selection-menu');
        await tester.pumpAndSettle();
        expect(find.text('Save to playlist'), findsNothing);
      }

      await openMenu();
      await tester.tap(find.text('Play'));
      await tester.pumpAndSettle();
      expect(player.offlineSelections.single, entries);
      expect(player.localQueueRequests, isEmpty);
      await openMenu();
      await tester.tap(find.text('Play next'));
      await tester.pumpAndSettle();
      final queue = player.state.offlineVideos;
      expect(queue, hasLength(4));
      expect(
          queue.sublist(1, 3).map((entry) => localMusicTrackId(entry.videoId)),
          entries.map((entry) => entry.videoId));
      expect(queue.map(playbackQueueId).toSet(), hasLength(4));
      expect(player.state.playQueue, queue.skip(1).map(playbackQueueId));
      expect(player.state.offlineCurrentlyPlaying, same(entries.first));
    });
  }

  testWidgets('Select all toggles back to an empty queue selection',
      (tester) async {
    await pump(tester, child: const MusicQueue());
    await tap(tester, 'music-queue-select-mode');
    await tester.tap(find.byTooltip('Select all'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    final clear = find.byTooltip('Deselect all');
    expect(clear.hitTestable(), findsOneWidget);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(find.text('0 selected'), findsOneWidget);
    expect(
        tester
            .widgetList<Checkbox>(find.byType(Checkbox))
            .map((box) => box.value),
        [false, false]);
    expect(find.byTooltip('Select all').hitTestable(), findsOneWidget);
  });

  for (final playNext in [true, false]) {
    final action = playNext ? 'Play next' : 'Add to queue';
    testWidgets(
        'device queue $action copies selections in their displayed order',
        (tester) async {
      await seedDeviceQueue(tester);
      final originals = List.of(player.state.offlineVideos);
      final playing = player.state.offlineCurrentlyPlaying;
      // Playback order differs from the source list and selection order.
      await player.seed(
          player.state.copyWith(offlineVideos: originals.reversed.toList()));
      await pump(tester, child: const MusicQueue());
      Finder row(DownloadedVideo video) =>
          find.byKey(ValueKey('music-queue-${playbackQueueId(video)}'));
      expect(tester.getTopLeft(row(originals.first)).dy,
          lessThan(tester.getTopLeft(row(originals.last)).dy));
      await startQueueSelection(tester, row(originals.last));
      await tester.pumpAndSettle();
      await tester.tap(row(originals.first));
      await tester.pumpAndSettle();
      await tap(tester, 'music-queue-selection-menu');
      await tester.pumpAndSettle();
      expect(find.text(action).hitTestable(), findsOneWidget);
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();

      final entries = player.state.offlineVideos;
      final originalIds = originals.map(playbackQueueId).toSet();
      final copies = {
        for (final entry in entries)
          if (!originalIds.contains(playbackQueueId(entry)))
            playbackQueueId(entry):
                localMusicTrackForPlayback(entry.videoId)?.playbackId,
      };
      expect(copies.length, 2);
      final upcoming = player.state.playQueue.toList();
      expect(upcoming, hasLength(3));
      expect(playNext ? upcoming.last : upcoming.first,
          playbackQueueId(originals.last));
      final copiedIds = playNext ? upcoming.take(2) : upcoming.skip(1);
      expect(copiedIds.map((id) => copies[id]),
          originals.map((entry) => entry.videoId));
      expect(player.state.offlineCurrentlyPlaying, same(playing));
    });
  }

  testWidgets('drag handle moves a repeat occurrence in playback order',
      (tester) async {
    final songs = assignPlaybackQueueIds([song, next, song]);
    final repeat = playbackQueueId(songs.last);
    await player.seed(player.state.copyWith(
        videos: songs,
        currentlyPlaying: songs.first,
        playQueue: ListQueue.of([next.videoId, repeat])));
    await pump(tester, size: const Size(1024, 720));
    final row = find.byKey(ValueKey('music-queue-$repeat'));
    final rowHeight = tester.getSize(row).height;
    final handle = find.byKey(ValueKey('music-queue-drag-$repeat'));

    await tester.drag(handle, Offset(0, -rowHeight * 0.9));
    await tester.pumpAndSettle();

    expect(player.state.playQueue.toList(), [repeat, next.videoId]);
    expect(player.state.currentQueueId, playbackQueueId(songs.first));
    expect(player.sought, isNull);
  });

  testWidgets('dragging a previous song across the current song queues it next',
      (tester) async {
    final earlier = next.copyWith(videoId: 'earlier');
    final tail = next.copyWith(videoId: 'tail');
    final duplicate = song.copyWith(queueEntryId: 'previous');
    final previous = playbackQueueId(duplicate);
    final current = player.state.currentlyPlaying!;
    final currentId = playbackQueueId(current);
    final position = player.state.position;
    await player.seed(player.state.copyWith(
      videos: [earlier, duplicate, current, next, tail],
      playedVideos: [earlier.videoId, previous],
      playQueue: ListQueue.of([next.videoId, tail.videoId]),
    ));
    await pump(tester, size: const Size(1024, 720));
    final handle = find.byKey(ValueKey('music-queue-drag-$previous'));
    expect(handle.hitTestable(), findsOneWidget);

    await tap(tester, 'music-queue-lock');
    expect(handle, findsNothing);
    await tap(tester, 'music-queue-lock');

    final row = find.byKey(ValueKey('music-queue-$previous'));
    await tester.drag(handle, Offset(0, tester.getSize(row).height * 0.9));
    await tester.pumpAndSettle();

    expect(player.state.playedVideos, [earlier.videoId]);
    expect(player.state.playQueue.toList(),
        [previous, next.videoId, tail.videoId]);
    expect(player.state.currentQueueId, currentId);
    expect(player.state.currentlyPlaying, same(current));
    expect(player.state.position, position);
    expect(player.sought, isNull);
  });

  testWidgets('the current song can be dragged down and up in the phone queue',
      (tester) async {
    final songs = assignPlaybackQueueIds([song, song, next]);
    final current = songs.first;
    final currentId = playbackQueueId(current);
    final duplicateId = playbackQueueId(songs[1]);
    await player.seed(player.state.copyWith(
      videos: songs,
      currentlyPlaying: current,
      playQueue: ListQueue.of([duplicateId, next.videoId]),
      isPlaying: true,
      mediaEvent: const MediaEvent(state: MediaState.playing),
    ));
    await pump(tester);
    await tap(tester, 'music-player-queue');
    final handle = find.byKey(ValueKey('music-queue-drag-$currentId'));
    final row = find.byKey(ValueKey('music-queue-$currentId'));
    final duplicate = find.byKey(ValueKey('music-queue-$duplicateId'));
    final rowHeight = tester.getSize(row).height;
    final before = player.state;

    await tap(tester, 'music-queue-lock');
    expect(handle, findsNothing);
    await tap(tester, 'music-queue-lock');
    expect(handle.hitTestable(), findsOneWidget);

    await tester.drag(handle, Offset(0, rowHeight * 0.9));
    await tester.pumpAndSettle();
    expect(
        tester.getCenter(row).dy, greaterThan(tester.getCenter(duplicate).dy));
    expect(player.state.playedVideos, [duplicateId]);
    expect(player.state.playQueue.toList(), [next.videoId]);
    expect(player.state.currentlyPlaying, same(current));
    expect(player.state.position, before.position);
    expect(player.state.isPlaying, isTrue);

    await tester.drag(handle, Offset(0, -rowHeight * 0.9));
    await tester.pumpAndSettle();
    expect(tester.getCenter(row).dy, lessThan(tester.getCenter(duplicate).dy));
    expect(player.state.playedVideos, isEmpty);
    expect(player.state.playQueue.toList(), [duplicateId, next.videoId]);
    expect(player.state.currentlyPlaying, same(current));
    expect(player.state.position, before.position);
    expect(player.state.mediaCommand, same(before.mediaCommand));
    expect(player.sought, isNull);
  });

  testWidgets('queue summary shows its source and the entire listening order',
      (tester) async {
    final longTrack = song.copyWith(lengthSeconds: 45000);
    final songs = assignPlaybackQueueIds(
        [longTrack, next.copyWith(lengthSeconds: 1), longTrack]);
    player.queueTitle = 'A very long name for a music playlist';
    await player.seed(player.state.copyWith(
      videos: songs,
      playedVideos: [playbackQueueId(songs.first)],
      currentlyPlaying: songs[1],
      playQueue: ListQueue.of([playbackQueueId(songs.last)]),
    ));
    await pump(tester, size: const Size(320, 568), scale: 2);
    await tap(tester, 'music-player-queue');
    expect(find.text(player.queueTitle!), findsOneWidget);
    expect(find.text('3 songs'), findsOneWidget);
    expect(find.text('Total duration 25:00:01'), findsOneWidget);
    await tap(tester, 'music-queue-lock');
    expect(find.text('Queue editing locked'), findsOneWidget);
    expect(find.text('3 songs'), findsOneWidget);
    await tap(tester, 'music-queue-select-mode');
    expect(find.text('0 selected'), findsOneWidget);
    expect(find.text(player.queueTitle!), findsNothing);
    await pressAndroidBack(tester);
    expect(find.text(player.queueTitle!), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'queue summary distinguishes partial, total and unavailable duration',
      (tester) async {
    player.queueComplete = false;
    await pump(tester, child: const MusicQueue());
    expect(find.text('2 songs'), findsOneWidget);
    expect(find.text('Known duration 06:00'), findsOneWidget);
    expect(find.text('Queue'), findsNothing);
    player.queueComplete = true;
    player.playlistLoadingRevision.value++;
    await tester.pump();
    expect(find.text('Total duration 06:00'), findsOneWidget);
    final live = next.copyWith(liveNow: true);
    final upcoming = next.copyWith(videoId: 'upcoming', isUpcoming: true);
    await player.seed(player.state.copyWith(videos: [song, live, upcoming]));
    await tester.pump();
    expect(find.text('Known duration 03:00'), findsOneWidget);
    final unknown = song.copyWith(lengthSeconds: 0);
    await player.seed(player.state.copyWith(
        videos: [unknown, live, upcoming], currentlyPlaying: unknown));
    await tester.pump();
    expect(find.text('Duration unavailable'), findsOneWidget);
  });

  const queueServer = Server(url: 'https://queue.example', inUse: true);
  const transferServer = Server(url: 'https://downloads.example');
  const currentServer = Server(url: 'https://current.example');
  Future<_UpcomingDownloads> openUpcomingMenu(WidgetTester tester,
      {bool splitSources = false, List<String>? cacheAccounts}) async {
    const cache = MethodChannel('videre/proxy');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(cache, (call) async {
      if (call.method == 'cachedMusicSongs') {
        final arguments = call.arguments as Map<Object?, Object?>;
        cacheAccounts?.add(arguments['accountId'] as String);
        return <Object?>[];
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(cache, null));
    await tester.runAsync(() async {
      await db.upsertServer(queueServer);
      if (splitSources) {
        await db.upsertServer(transferServer);
        await db.useServer(currentServer);
        await InstanceActivityPreferences.save(
            db,
            InstanceActivity.music,
            InstanceActivityPreference(
                primaryChoice:
                    InstanceActivityPreferences.choiceId(queueServer)));
        await InstanceActivityPreferences.save(
            db,
            InstanceActivity.downloads,
            InstanceActivityPreference(
                primaryChoice:
                    InstanceActivityPreferences.choiceId(transferServer)));
      }
      await app.initState();
    });
    final downloads = _UpcomingDownloads(player);
    addTearDown(downloads.close);
    await pump(tester,
        child: BlocProvider<DownloadManagerCubit>.value(
            value: downloads, child: const MusicQueue()));
    await tap(tester, 'music-queue-options');
    await tester.pumpAndSettle();
    return downloads;
  }

  testWidgets('upcoming downloads use traversal order and one job per upload',
      (tester) async {
    await tester.runAsync(() => settings.setUseSponsorBlock(true));
    final a = next.copyWith(videoId: 'queueSong001');
    final b = next.copyWith(videoId: 'queueSong002', isListed: true);
    final repeat = a.copyWith(queueEntryId: '${a.videoId}#1');
    final live = next.copyWith(videoId: 'queueLive001', liveNow: true);
    final hidden = next.copyWith(videoId: 'queueHide001', filterHide: true);
    final partial = next.copyWith(videoId: 'queuePart001');
    final played = next.copyWith(videoId: 'queuePast001');
    final inProgress = DownloadedVideo(
        videoId: partial.videoId,
        title: 'Partial transfer',
        lengthSeconds: 180,
        quality: 'audio',
        musicMetadata: partial.musicMetadata,
        audioOnly: true);
    await tester.runAsync(() => db.upsertDownload(inProgress));
    final upcoming = [b, live, a, hidden, partial, repeat].map(playbackQueueId);
    await player.seed(player.state.copyWith(
        videos: [played, song, a, repeat, partial, live, hidden, b],
        playedVideos: [played.videoId],
        playQueue: ListQueue.of(upcoming)));
    final cacheAccounts = <String>[];
    final downloads = await openUpcomingMenu(tester,
        splitSources: true, cacheAccounts: cacheAccounts);
    expect(
        find.text('0 of 6 upcoming songs available offline'), findsOneWidget);
    await tap(tester, 'music-queue-download-upcoming');
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<CheckboxListTile>(find.widgetWithText(
                CheckboxListTile, 'Remove SponsorBlock segments'))
            .value,
        isTrue);
    await tester.tap(find.text('Download on Wi-Fi only'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      await Future.doWhile(() async {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        await tester.pump();
        return find.byType(SnackBar).evaluate().isEmpty;
      }).timeout(const Duration(seconds: 5));
    });
    expect(downloads.requests.map((job) => job.id), [b.videoId, a.videoId]);
    for (final request in downloads.requests) {
      expect(request.audioOnly, isTrue);
      expect(request.policy?.removeSponsorSegments, isTrue);
      expect(request.policy?.wifiOnly, isTrue);
      expect(request.policy?.queueRequest?.sourceOwner,
          cachedMusicOwner(queueServer));
      expect(request.policy?.queueAccountId, queueServer.accountId);
    }
    expect(downloads.requests.first.source?.accounts.first.accountId,
        transferServer.accountId);
    expect(downloads.requests.last.source?.accounts.first.accountId,
        queueServer.accountId);
    expect(cacheAccounts.toSet(), {queueServer.accountId});
    expect(downloads.requests.first.policy!.queueRequest!.order,
        lessThan(downloads.requests.last.policy!.queueRequest!.order));
    expect(player.state.playQueue, upcoming);
    expect(db.getDownloadByVideoId(partial.videoId)?.toJson(),
        inProgress.toJson());
  });

  testWidgets('a changed upcoming queue retires the open download confirmation',
      (tester) async {
    final downloads = await openUpcomingMenu(tester);
    await tap(tester, 'music-queue-download-upcoming');
    await tester.pumpAndSettle();
    expect(find.text('Remove SponsorBlock segments'), findsOneWidget);
    await player.seed(player.state.copyWith(
        currentlyPlaying: next,
        playedVideos: [song.videoId],
        playQueue: ListQueue<String>()));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      await db.getServers();
    });
    expect(downloads.requests, isEmpty);
    expect(db.getDownloadByVideoId(next.videoId), isNull);
  });

  testWidgets('queue options reflect advancement while the menu is open',
      (tester) async {
    final queue = CountingVideoQueue([song, next]);
    await player.seed(player.state
        .copyWith(videos: queue, position: const Duration(seconds: 29)));
    await pump(tester, child: const MusicQueue());
    await tap(tester, 'music-queue-options');
    await tester.pumpAndSettle();
    expect(find.textContaining('0 of 1'), findsOneWidget);
    final action = find.byKey(const ValueKey('music-queue-download-upcoming'));
    expect(tester.widget<ListTile>(action).enabled, isFalse);
    queue.visits = 0;
    await player
        .seed(player.state.copyWith(position: const Duration(seconds: 31)));
    await tester.pump();
    expect(queue.visits, 0);
    await player.seed(player.state.copyWith(
        currentlyPlaying: next,
        playedVideos: [song.videoId],
        playQueue: ListQueue<String>()));
    await tester.pumpAndSettle();
    expect(
        find.text('0 of 0 upcoming songs available offline'), findsOneWidget);
    expect(tester.widget<ListTile>(action).enabled, isFalse);
  });

  testWidgets('queue options follow Music preference changes while open',
      (tester) async {
    final cacheAccounts = <String>[];
    await openUpcomingMenu(tester,
        splitSources: true, cacheAccounts: cacheAccounts);
    final action = find.byKey(const ValueKey('music-queue-download-upcoming'));
    expect(tester.widget<ListTile>(action).enabled, isTrue);
    expect(cacheAccounts, [queueServer.accountId]);

    final formerAction = tester.widget<ListTile>(action).onTap!;
    await tester.runAsync(() => InstanceActivityPreferences.save(
        db, InstanceActivity.music, InstanceActivityPreference()));
    formerAction();
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(action).enabled, isTrue);
    expect(cacheAccounts, [queueServer.accountId, currentServer.accountId]);

    await tester.runAsync(() async {
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(
              primaryChoice:
                  InstanceActivityPreferences.choiceId(queueServer)));
      await db.deleteServer(queueServer);
    });
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(action).enabled, isFalse);
    expect(cacheAccounts, [queueServer.accountId, currentServer.accountId]);
  });

  testWidgets('queue summary identifies downloaded and device-file queues',
      (tester) async {
    const downloaded = DownloadedVideo(
        videoId: 'offline-audio',
        title: 'Offline song',
        lengthSeconds: 83,
        quality: 'audio',
        audioOnly: true,
        downloadComplete: true);
    await player.seed(player.state.copyWith(
        videos: [],
        currentlyPlaying: null,
        offlineVideos: [downloaded],
        offlineCurrentlyPlaying: downloaded));
    await pump(tester, child: const MusicQueue());
    expect(find.text('Downloads'), findsOneWidget);
    expect(find.text('1 song'), findsOneWidget);
    expect(find.text('Total duration 01:23'), findsOneWidget);
    await tap(tester, 'music-queue-menu-${downloaded.videoId}');
    await tester.pumpAndSettle();
    expect(find.text('Play'), findsOneWidget);
    expect(find.text('Download audio'), findsNothing);
    expect(find.text('Play next'), findsNothing);
    expect(find.text('Add to queue'), findsNothing);
    await pressAndroidBack(tester);
    await seedDeviceQueue(tester);
    await tester.pumpAndSettle();
    expect(find.text('On this device'), findsOneWidget);
    expect(find.text('Downloads'), findsNothing);
    expect(find.text('Total duration 06:00'), findsOneWidget);
  });

  testWidgets('mixed queue marks only the missing pinned download unavailable',
      (tester) async {
    final file = DownloadedVideo(
        videoId: next.videoId,
        title: next.title!,
        lengthSeconds: 120,
        quality: 'audio',
        audioOnly: true,
        downloadComplete: true,
        storageUri: 'content://files/original',
        musicMetadata: next.musicMetadata);
    final pinned = next.copyWith(
        queueEntryId: '${next.videoId}#1',
        explicitMusicDownload: musicDownloadFingerprint(file));
    final pinnedId = playbackQueueId(pinned);
    await player.seed(player.state.copyWith(
        videos: [song, pinned, next],
        playQueue: ListQueue.of([pinnedId, next.videoId])));
    final downloads = _QueueDownloads(player);
    addTearDown(downloads.close);
    await pump(tester,
        child: BlocProvider<DownloadManagerCubit>.value(
            value: downloads, child: const MusicQueue()));

    ListTile row(String id) =>
        tester.widget<ListTile>(find.byKey(ValueKey('music-queue-$id')));
    final missing = find.text('File unavailable');
    expect(missing, findsOneWidget);
    expect(row(pinnedId).onTap, isNull);
    expect(row(next.videoId).onTap, isNotNull);
    expect(row(song.videoId).onTap, isNotNull);
    expect(row(song.videoId).selected, isTrue);
    await tap(tester, 'music-queue-menu-$pinnedId');
    await tester.pumpAndSettle();
    expect(find.text('Play'), findsNothing);
    expect(find.text('Play next'), findsNothing);
    expect(find.text('Add to queue'), findsNothing);
    expect(find.text('Remove from queue'), findsOneWidget);
    await pressAndroidBack(tester);

    await tester.runAsync(() async {
      await db
          .upsertDownload(file.copyWith(storageUri: 'content://files/other'));
      downloads.setVideos();
    });
    await tester.pump();
    expect(missing, findsOneWidget);
    await tester.runAsync(() async {
      await db.upsertDownload(file);
      downloads.setVideos();
    });
    await tester.pump();
    expect(missing, findsNothing);
    expect(row(pinnedId).onTap, isNotNull);
    expect(row(next.videoId).onTap, isNotNull);
    await tester.pumpAndSettle();
  });

  testWidgets('Retry selects the failed occurrence among duplicate songs',
      (tester) async {
    final previousCatalog = musicCatalogService;
    final catalog = _SkippedSongCatalog();
    musicCatalogService = catalog;
    addTearDown(() => musicCatalogService = previousCatalog);
    await seedSongActions(tester);
    final queue = assignPlaybackQueueIds([songActionsTrack, songActionsTrack]);
    final failed = playbackQueueId(queue.first);
    final playing = playbackQueueId(queue.last);
    player.unavailableOccurrence = failed;
    await player.seed(player.state.copyWith(
      videos: queue,
      playedVideos: [failed],
      currentlyPlaying: queue.last,
      playQueue: ListQueue<String>(),
    ));
    await pump(tester, child: const MusicQueue());

    final failedRow = find.byKey(ValueKey('music-queue-$failed'));
    final retry =
        find.descendant(of: failedRow, matching: find.byTooltip('Retry'));
    expect(retry, findsOneWidget);
    expect(
        find.descendant(
            of: failedRow, matching: find.text('Could not start this song.')),
        findsOneWidget);
    expect(find.byKey(ValueKey('music-queue-retry-$playing')), findsNothing);
    final findVersion = find.descendant(
        of: find.byKey(ValueKey(('music-queue-row', failed))),
        matching: find.text('Find another version'));
    expect(findVersion, findsOneWidget);
    expect(find.text('Find another version'), findsOneWidget);
    await tester.tap(findVersion);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(catalog.requests.map(playbackQueueId), [failed]);
    expect(player.state.currentQueueId, playing);
    expect(find.text('No matching version was found.'), findsOneWidget);
    await chooseAndWait(tester, retry, () {
      if (player.state.currentQueueId != failed) return false;
      // Only the queue view is mounted. Supply the decoder's ready event
      // so the player completes the retried selection.
      player.setEvent(const MediaEvent(state: MediaState.ready));
      return true;
    });
    expect(player.musicSelectionFeedback.value, isNull);
    expect(player.state.playQueue, [playing]);
  });

  testWidgets('wide touch keeps Now Playing and the ordered queue side by side',
      (tester) async {
    final songs = assignPlaybackQueueIds([song, next, song]);
    final repeat = playbackQueueId(songs.last);
    await player.seed(player.state.copyWith(
        videos: songs,
        currentlyPlaying: songs.first,
        playQueue: ListQueue.of([repeat, next.videoId])));
    await pump(tester, size: const Size(1024, 720));
    expect(find.bySemanticsLabel('Now playing'), findsOneWidget);
    expect(find.bySemanticsLabel('Queue'), findsOneWidget);
    final repeatedRow = find.byKey(ValueKey('music-queue-$repeat'));
    final nextRow = find.byKey(ValueKey('music-queue-${next.videoId}'));
    expect(tester.getTopLeft(repeatedRow).dy,
        lessThan(tester.getTopLeft(nextRow).dy));
    final indicator = find.byKey(const ValueKey('music-queue-active'));
    expect(tester.widget<Icon>(indicator).icon, Icons.play_arrow_rounded);
    await player.seed(player.state.copyWith(
        isPlaying: true,
        mediaEvent: const MediaEvent(state: MediaState.playing)));
    await tester.pump();
    expect(tester.widget<Icon>(indicator).icon, Icons.equalizer);
    expect(find.byType(MusicQueue), findsOneWidget);
    expect(
        find.byKey(const ValueKey('music-player-close-queue')), findsNothing);
    expect(find.byKey(const ValueKey('music-player-queue')), findsNothing);
    final playback =
        tester.getRect(find.byKey(const ValueKey('music-now-playing-scroll')));
    final queue = tester.getRect(find.byType(MusicQueue));
    expect(playback.right, lessThanOrEqualTo(queue.left));
    expect(playback.width, closeTo(queue.width, 1));
    expect(
        tester.getRect(find.byKey(const ValueKey('music-player-play'))).bottom,
        lessThanOrEqualTo(playback.bottom));
    expect(find.byKey(const ValueKey('music-queue-shuffle')).hitTestable(),
        findsOneWidget);
    expect(player.state.currentlyPlaying, songs.first);
  });

  for (final wide in [false, true]) {
    testWidgets('Music queue minimizes on a row flick at the top, wide=$wide',
        (tester) async {
      await pump(tester,
          size: wide ? const Size(1024, 720) : const Size(390, 844));
      if (!wide) await tap(tester, 'music-player-queue');
      final playback = player.state;
      final nextRow = find.byKey(ValueKey('music-queue-${next.videoId}'));
      await tester.fling(nextRow, const Offset(-56, 0), 1200);
      await tester.pumpAndSettle();
      expect(find.byType(MusicQueue), findsOneWidget);

      await tester.fling(nextRow, const Offset(0, 56), 1200);
      await tester.pumpAndSettle();
      expect(find.byType(MusicQueue), findsNothing);
      expect(find.byKey(const ValueKey('music-player-queue')).hitTestable(),
          findsOneWidget);
      expect(player.state, same(playback));

      await tap(tester, 'music-player-queue');
      expect(nextRow.hitTestable(), findsOneWidget);
      expect(player.state, same(playback));
    });
  }

  testWidgets('Music queue scrolls to the top before a fresh pull can close it',
      (tester) async {
    final upcoming =
        List.generate(25, (index) => next.copyWith(videoId: 'flick-$index'));
    await player.seed(player.state.copyWith(
      videos: [song, ...upcoming],
      playQueue: ListQueue.of(upcoming.map(playbackQueueId)),
    ));
    await pump(tester);
    await tap(tester, 'music-player-queue');
    final viewport = find.descendant(
        of: find.byType(MusicQueue), matching: find.byType(Scrollable));
    final position = tester.state<ScrollableState>(viewport).position;
    final start = tester.getTopLeft(viewport) + const Offset(100, 30);

    await tester.dragFrom(start, const Offset(0, -125));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));

    await tester.flingFrom(start, const Offset(0, 220), 1200);
    await tester.pumpAndSettle();
    expect(position.extentBefore, 0);
    expect(find.byType(MusicQueue), findsOneWidget);

    await tester.flingFrom(start, const Offset(0, 56), 1200);
    await tester.pumpAndSettle();
    expect(find.byType(MusicQueue), findsNothing);
  });

  testWidgets(
      'opening a long queue and Jump to current reveal its active occurrence',
      (tester) async {
    final history =
        List.generate(30, (index) => next.copyWith(videoId: 'earlier-$index'));
    await player.seed(player.state.copyWith(
      videos: [song, next, ...history],
      playedVideos: history.map(playbackQueueId).toList(),
      playQueue: ListQueue.of([next.videoId]),
    ));
    await pump(tester);
    await tap(tester, 'music-player-queue');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-queue-active')).hitTestable(),
        findsOneWidget);
    expect(find.byKey(const ValueKey('music-queue-earlier-0')).hitTestable(),
        findsNothing);

    final scroller = find.descendant(
        of: find.byType(MusicQueue), matching: find.byType(Scrollable));
    tester.state<ScrollableState>(scroller).position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-queue-active')).hitTestable(),
        findsNothing);
    final jump = find.byKey(const ValueKey('music-queue-jump-current'));
    expect(jump.hitTestable(), findsOneWidget);
    await tester.tap(jump);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-queue-active')).hitTestable(),
        findsOneWidget);
  });

  Future<void> advanceQueue(
      WidgetTester tester, List<Video> songs, int index) async {
    await player.seed(player.state.copyWith(
      videos: songs,
      currentlyPlaying: songs[index],
      playedVideos: songs.take(index).map(playbackQueueId).toList(),
      playQueue: ListQueue.of(songs.skip(index + 1).map(playbackQueueId)),
    ));
    await tester.pumpAndSettle();
  }

  for (final size in [const Size(390, 844), const Size(1024, 720)]) {
    testWidgets('queue skips progress ticks but updates on track change $size',
        (tester) async {
      await pump(tester, size: size);
      if (size.width < 600) await tap(tester, 'music-player-queue');
      await tester.pumpAndSettle();
      final list = find.byType(ReorderableListView);
      final original = tester.widget(list);
      await player.seed(player.state.copyWith(
        position: const Duration(seconds: 31),
        bufferedPosition: const Duration(seconds: 42),
        mediaEvent: const MediaEvent(
            state: MediaState.ready, type: MediaEventType.progress),
      ));
      await tester.pump();
      expect(tester.widget(list), same(original));
      await player.seed(player.state.copyWith(
        currentlyPlaying: next,
        playedVideos: [song.videoId],
        playQueue: ListQueue<String>(),
      ));
      await tester.pump();
      expect(tester.widget(list), isNot(same(original)));
    });
  }

  testWidgets('queue Find reuses row labels while typing and during playback',
      (tester) async {
    final metadata = _CountingQueueMetadata();
    final songs = [
      song.copyWith(musicMetadata: metadata),
      for (var i = 0; i < 600; i++)
        next.copyWith(videoId: 'queue-filler-$i', musicMetadata: metadata),
    ];
    await player.seed(player.state.copyWith(
      videos: songs,
      currentlyPlaying: song,
      playQueue: ListQueue.of(songs.skip(1).map(playbackQueueId)),
    ));
    await pump(tester);
    await tap(tester, 'music-player-queue');
    await tap(tester, 'music-queue-find');
    await tester.pumpAndSettle();
    final query = find.byKey(const ValueKey('music-queue-find-query'));
    metadata.titleReads = 0;
    for (final input in ['S', 'So', 'Son', 'Song']) {
      await tester.enterText(query, input);
      await tester.pumpAndSettle();
    }
    expect(metadata.titleReads, 0);
    expect(
        tester
            .widget<ListView>(find.byKey(const ValueKey('Song')))
            .semanticChildCount,
        songs.length);
    var field = tester.widget<TextField>(query);
    var rebuilds = 0;
    for (var i = 1; i <= 6; i++) {
      await player.seed(player.state.copyWith(position: Duration(seconds: i)));
      await tester.pump();
      final updated = tester.widget<TextField>(query);
      if (!identical(updated, field)) rebuilds++;
      field = updated;
    }
    expect(rebuilds, 0);
    expect(field.controller!.text, 'Song');
  });

  testWidgets('queue updates Retry when a mounted song fails or recovers',
      (tester) async {
    await pump(tester, child: const MusicQueue());
    final id = player.state.currentQueueId!;
    final retry = find.byKey(ValueKey('music-queue-retry-$id'));
    expect(retry, findsNothing);
    for (final failed in [true, false]) {
      player.unavailableOccurrence = failed ? id : null;
      await player.seed(
          player.state.copyWith(position: Duration(seconds: failed ? 31 : 32)));
      await tester.pump();
      expect(retry, failed ? findsOneWidget : findsNothing);
    }
  });

  testWidgets(
      'phone queue Find reveals the exact duplicate in a locked live queue',
      (tester) async {
    final fillers = List.generate(
        36, (index) => next.copyWith(videoId: 'queue-filler-$index'));
    final songs = assignPlaybackQueueIds([song, song, ...fillers]);
    final duplicateId = playbackQueueId(songs[1]);
    await player.seed(player.state.copyWith(
      videos: songs,
      currentlyPlaying: songs.first,
      playQueue: ListQueue.of([
        ...fillers.reversed.map(playbackQueueId),
        duplicateId,
      ]),
    ));
    await pump(tester);
    await tap(tester, 'music-player-queue');
    await tap(tester, 'music-queue-lock');
    final before = player.state;
    final duplicate = find.byKey(ValueKey('music-queue-$duplicateId'));
    expect(duplicate.hitTestable(), findsNothing);

    await tap(tester, 'music-queue-find');
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 290);
    addTearDown(tester.view.resetViewInsets);
    await tester.enterText(
        find.byKey(const ValueKey('music-queue-find-query')), 'SoNg');
    await tester.pumpAndSettle();

    final first = find.byKey(const ValueKey('music-queue-find-result-song'));
    final second = find.byKey(ValueKey('music-queue-find-result-$duplicateId'));
    expect(tester.getTopLeft(first).dy, lessThan(tester.getTopLeft(second).dy));
    expect((tester.widget<ListTile>(first).leading! as Text).semanticsLabel,
        'Queue position 1');
    expect((tester.widget<ListTile>(second).leading! as Text).data,
        '${songs.length}');
    expect(tester.getBottomRight(second).dy, lessThan(844 - 290));
    await tester.tap(second);
    await tester.pumpAndSettle();
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('music-queue-find-query')), findsNothing);
    expect(duplicate.hitTestable(), findsOneWidget);
    final tile = tester.widget<ListTile>(duplicate);
    expect(tile.selected, isFalse);
    expect((tile.shape! as RoundedRectangleBorder).side.width, 2);
    expect(find.byKey(ValueKey('music-queue-drag-$duplicateId')), findsNothing);
    expect(settings.state.musicQueueLocked, isTrue);
    expect(player.state, same(before));
    expect(player.state.position, const Duration(seconds: 30));
  });

  testWidgets(
      'tablet queue Find clears the query and refreshes results in live order',
      (tester) async {
    Video songByArtist(String id, String title) => next.copyWith(
        videoId: id,
        musicMetadata: MusicMetadata(title: title, artist: 'Café Ensemble'));
    final first = songByArtist('first-match', 'First match');
    final second = songByArtist('second-match', 'Second match');
    final added = songByArtist('added-match', 'New match');
    ListQueue<String> order(List<Video> songs) =>
        ListQueue.of(songs.map(playbackQueueId));
    Finder result(String id) =>
        find.byKey(ValueKey('music-queue-find-result-$id'));
    final query = find.byKey(const ValueKey('music-queue-find-query'));
    await player.seed(player.state.copyWith(
      videos: [song, second, next, first],
      playQueue: order([first, next, second]),
    ));
    await pump(tester, size: const Size(1024, 720));
    expect(find.byType(MusicQueue), findsOneWidget);
    await tap(tester, 'music-queue-find');
    await tester.pumpAndSettle();
    await tester.enterText(query, 'missing');
    await tester.pumpAndSettle();
    expect(find.text('No results found.'), findsOneWidget);
    final material = MaterialLocalizations.of(tester.element(query));
    await tester.tap(find.byTooltip(material.clearButtonTooltip));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(query).controller!.text, isEmpty);
    expect(result('next').hitTestable(), findsOneWidget);
    await pressAndroidBack(tester);
    expect(query, findsNothing);
    expect(find.byType(MusicQueue), findsOneWidget);

    await tap(tester, 'music-queue-find');
    await tester.pumpAndSettle();
    await tester.enterText(query, 'CAFE ensemble');
    await tester.pumpAndSettle();
    expect(result('next'), findsNothing);
    expect(tester.getTopLeft(result('first-match')).dy,
        lessThan(tester.getTopLeft(result('second-match')).dy));

    await player.seed(player.state.copyWith(
      videos: [song, second, next, added],
      playQueue: order([second, added, next]),
    ));
    final beforeReveal = player.state;
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(query).controller!.text, 'CAFE ensemble');
    expect(result('first-match'), findsNothing);
    expect(
        (tester.widget<ListTile>(result('second-match')).leading! as Text)
            .semanticsLabel,
        'Queue position 2');
    expect(tester.getTopLeft(result('second-match')).dy,
        lessThan(tester.getTopLeft(result('added-match')).dy));
    await tester.tap(result('added-match'));
    await tester.pumpAndSettle();

    expect(query, findsNothing);
    expect(find.byKey(const ValueKey('music-queue-added-match')).hitTestable(),
        findsOneWidget);
    expect(find.byKey(const ValueKey('music-queue-next')).hitTestable(),
        findsOneWidget);
    expect(player.state, same(beforeReveal));
  });

  testWidgets('queue Find follows saved title changes while the query is open',
      (tester) async {
    final library = MusicLibraryService.forProfile(db, app.state.profileId);
    await tester.runAsync(() => library.save(MusicLibraryEntry.song(next)));
    await pump(tester, child: const MusicQueue());
    await tap(tester, 'music-queue-find');
    await tester.pumpAndSettle();
    final query = find.byKey(const ValueKey('music-queue-find-query'));
    const savedTitle = 'My live version';
    await tester.enterText(query, savedTitle);
    await tester.pumpAndSettle();
    expect(find.text('No results found.'), findsOneWidget);

    expect(
        await tester.runAsync(() => library.setSavedSongTitle(
            next.videoId, savedTitle,
            isCurrent: () => true)),
        isTrue);
    await tester.pumpAndSettle();

    final result = find.byKey(const ValueKey('music-queue-find-result-next'));
    expect(find.descendant(of: result, matching: find.text(savedTitle)),
        findsOneWidget);
    await tester.tap(result);
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('music-queue-next'));
    expect(find.descendant(of: row, matching: find.text(savedTitle)),
        findsOneWidget);
    expect(player.state.currentQueueId, song.videoId);
  });

  testWidgets(
      'queue advancement keeps a visible row still and reveals a clipped or offscreen occurrence',
      (tester) async {
    final songs = assignPlaybackQueueIds(List.generate(
        40,
        (i) => i == 12 || i == 13 || i == 32
            ? song
            : next.copyWith(videoId: 'track-$i')));
    Finder row(int i) =>
        find.byKey(ValueKey('music-queue-${playbackQueueId(songs[i])}'));
    await advanceQueue(tester, songs, 12);
    await pump(tester, child: const MusicQueue());
    await tester.pumpAndSettle();
    final scroll = find.byType(Scrollable);
    final bounds = tester.getRect(scroll);
    final position = tester.state<ScrollableState>(scroll).position;
    // Put the following row fully in view near the bottom and clip its successor.
    position.jumpTo(
        position.pixels + tester.getRect(row(13)).bottom - bounds.bottom + 10);
    await tester.pumpAndSettle();
    final before = position.pixels;
    expect(tester.getRect(row(13)).bottom, closeTo(bounds.bottom - 10, 1));
    await advanceQueue(tester, songs, 13);
    expect(position.pixels, before);
    expect(tester.widget<ListTile>(row(13)).selected, isTrue);

    final clipped = tester.getRect(row(14));
    expect(clipped.top, lessThan(bounds.bottom));
    expect(clipped.bottom, greaterThan(bounds.bottom));
    await advanceQueue(tester, songs, 14);
    expect(tester.getRect(row(14)).bottom, lessThanOrEqualTo(bounds.bottom));
    expect(tester.getRect(row(14)).top, greaterThanOrEqualTo(bounds.top));

    expect(row(32).hitTestable(), findsNothing);
    await advanceQueue(tester, songs, 32);
    expect(row(32).hitTestable(), findsOneWidget);
    expect(tester.widget<ListTile>(row(32)).selected, isTrue);
    expect(tester.getRect(row(32)).bottom, lessThanOrEqualTo(bounds.bottom));
    expect(tester.getRect(row(32)).top, greaterThanOrEqualTo(bounds.top));
  });

  for (final cancel in [false, true]) {
    testWidgets(
        'queue advancement waits for a held scroll to ${cancel ? 'cancel' : 'end'} before revealing the current occurrence',
        (tester) async {
      final songs = assignPlaybackQueueIds(List.generate(
          32,
          (i) => i == 0 || i == 16 || i == 31
              ? song
              : next.copyWith(videoId: 'track-$i')));
      Finder row(int i) =>
          find.byKey(ValueKey('music-queue-${playbackQueueId(songs[i])}'));
      await advanceQueue(tester, songs, 0);
      await pump(tester, child: const MusicQueue());
      final scroll = find.byType(Scrollable);
      final position = tester.state<ScrollableState>(scroll).position;
      final gesture = await tester.startGesture(tester.getCenter(scroll));
      await gesture.moveBy(const Offset(0, -130));
      await gesture.moveBy(const Offset(0, -40));
      await tester.pump(const Duration(milliseconds: 250));
      final heldOffset = position.pixels;
      expect(heldOffset, greaterThan(0));

      await advanceQueue(tester, songs, 31);
      expect(position.pixels, heldOffset);
      expect(row(31).hitTestable(), findsNothing);

      if (cancel) {
        // A second skip supersedes the pending reveal while the finger is down.
        await advanceQueue(tester, songs, 16);
        expect(position.pixels, heldOffset);
        expect(row(16).hitTestable(), findsNothing);
        await gesture.cancel();
      } else {
        await gesture.up();
      }
      await tester.pumpAndSettle();
      final target = row(cancel ? 16 : 31);
      expect(target.hitTestable(), findsOneWidget);
      expect(tester.widget<ListTile>(target).selected, isTrue);
      if (cancel) expect(row(31).hitTestable(), findsNothing);
    });
  }

  testWidgets('remote focus keeps the selected Music queue row visible',
      (tester) async {
    final upcoming = List.generate(
        30,
        (index) => next.copyWith(
            videoId: 'upcoming-$index',
            musicMetadata:
                MusicMetadata(title: 'Upcoming $index', artist: 'Singer')));
    await player.seed(player.state.copyWith(
      videos: [song, ...upcoming],
      playQueue: ListQueue.of(upcoming.map(playbackQueueId)),
    ));
    await pump(tester,
        size: const Size(1024, 720), child: const MusicQueue(television: true));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('music-queue-upcoming-6'));
    expect(row.hitTestable(), findsOneWidget);
    Focus.of(tester.element(find.text('Upcoming 6'))).requestFocus();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(row.hitTestable(), findsOneWidget,
        reason: 'Focusing a row must reveal that row, not the whole sliver');
    final viewport = tester.getRect(find.byType(Scrollable));
    expect(tester.getRect(row).center.dy, closeTo(viewport.center.dy, 1));
  });

  testWidgets('queue reorder accepts accessibility moves without a drag',
      (tester) async {
    final songs = assignPlaybackQueueIds([song, next, song]);
    final initialOrder = songs.skip(1).map(playbackQueueId).toList();
    await player.seed(player.state.copyWith(
        videos: songs,
        currentlyPlaying: songs.first,
        playQueue: ListQueue.of(initialOrder)));
    await pump(tester, size: const Size(1024, 720));

    // Flutter's custom semantics actions invoke this callback directly.
    final list =
        tester.widget<ReorderableListView>(find.byType(ReorderableListView));
    list.onReorder(2, 1);
    expect(player.state.playQueue.toList(), initialOrder.reversed.toList());
    expect(player.state.currentlyPlaying, songs.first);
  });

  testWidgets('a queue order change retires a pending indexed drag',
      (tester) async {
    final songs = assignPlaybackQueueIds([song, next, song]);
    final initialOrder = songs.skip(1).map(playbackQueueId).toList();
    await player.seed(player.state.copyWith(
        videos: songs,
        currentlyPlaying: songs.first,
        playQueue: ListQueue.of(initialOrder)));
    await pump(tester, size: const Size(1024, 720));
    ReorderableListView list() =>
        tester.widget<ReorderableListView>(find.byType(ReorderableListView));
    list().onReorderStart!(1);
    final newOrder = initialOrder.reversed.toList();
    await player.seed(player.state.copyWith(playQueue: ListQueue.of(newOrder)));
    await tester.pump();
    list().onReorder(1, 3);
    expect(player.state.playQueue.toList(), newOrder);
    expect(player.state.currentlyPlaying, songs.first);
  });

  testWidgets('appending to the queue retires a pending indexed drag',
      (tester) async {
    final appended = next.copyWith(videoId: 'appended');
    final songs = assignPlaybackQueueIds([song, next, song]);
    final initialOrder = songs.skip(1).map(playbackQueueId).toList();
    await player.seed(player.state.copyWith(
        videos: songs,
        currentlyPlaying: songs.first,
        playQueue: ListQueue.of(initialOrder)));
    await pump(tester, size: const Size(1024, 720));
    ReorderableListView list() =>
        tester.widget<ReorderableListView>(find.byType(ReorderableListView));
    list().onReorderStart!(2);
    final newOrder = [...initialOrder, appended.videoId];
    await player.seed(player.state.copyWith(
        videos: [...songs, appended], playQueue: ListQueue.of(newOrder)));
    await tester.pump();

    list().onReorder(2, 1);
    expect(player.state.playQueue.toList(), newOrder);
    expect(player.state.currentlyPlaying, songs.first);
  });

  testWidgets('completed song forwards Play to the shared audio decoder',
      (tester) async {
    await player.seed(player.state.copyWith(
        position: const Duration(seconds: 180),
        mediaEvent: const MediaEvent(state: MediaState.completed)));
    await pump(tester);
    await tap(tester, 'music-player-play');
    expect(player.sought, isNull);
    expect(player.state.mediaCommand!.type, MediaCommandType.play);
  });

  testWidgets('a stale seek gesture cannot move a replacement song',
      (tester) async {
    await pump(tester);
    final oldSlider = tester
        .widget<Slider>(find.byKey(const ValueKey('music-player-progress')));
    oldSlider.onChanged!(120000);
    await player.seed(
        player.state.copyWith(currentlyPlaying: next, position: Duration.zero));
    await tester.pump();
    oldSlider.onChangeEnd!(120000);
    await tester.pump();
    expect(player.sought, isNull);
    expect(
        tester
            .widget<Slider>(find.byKey(const ValueKey('music-player-progress')))
            .value,
        0);
  });

  testWidgets(
      'full player previews the proposed lyric without changing playback',
      (tester) async {
    await pump(tester);
    final changes = ChangeNotifier();
    addTearDown(changes.dispose);
    player.publishResolvedMusicLyrics(
      const MusicLyrics.synced([
        (start: Duration(seconds: 20), text: 'At the window'),
        (start: Duration(seconds: 60), text: 'Across the water'),
      ], breakStarts: [
        Duration(seconds: 65)
      ], displayTextByCue: {
        1: 'Across the water\nunder the moon'
      }),
      const Duration(seconds: 2),
      mayRead: () => true,
      sourceChanges: changes,
    );
    final progress = find.byKey(const ValueKey('music-player-progress'));
    final hint = find.byKey(const ValueKey('music-player-scrub-preview'));
    final cue = find.byKey(const ValueKey('music-player-scrub-lyric'));
    final rect = tester.getRect(progress);
    final slider = tester.widget<Slider>(progress);
    slider.onChanged!(61700);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(cue).data, 'At the window');
    slider.onChanged!(62700);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(cue).data, 'Across the water\nunder the moon');
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('music-player-scrub-time')))
            .data,
        '01:02.7');
    expect(tester.getRect(progress), rect);
    expect(player.sought, isNull);
    expect(player.currentMusicLyric.value, 'At the window');
    slider.onChanged!(68700);
    await tester.pumpAndSettle();
    expect(cue, findsNothing);
    expect(hint, findsOneWidget);
    await player.seed(player.state.copyWith(currentlyPlaying: next));
    await tester.pumpAndSettle();
    expect(hint, findsNothing);
    slider.onChangeEnd!(68700);
    expect(player.sought, isNull);
  });

  testWidgets('rotation cancels an unfinished seek without moving the song',
      (tester) async {
    await pump(tester);
    final oldSlider = tester
        .widget<Slider>(find.byKey(const ValueKey('music-player-progress')));
    oldSlider.onChanged!(120000);
    await tester.pump();
    await pump(tester, size: const Size(680, 256));
    oldSlider.onChangeEnd!(120000);
    await tester.pump();
    expect(player.sought, isNull);
    expect(
        tester
            .widget<Slider>(find.byKey(const ValueKey('music-player-progress')))
            .value,
        30000);
    expect(tester.takeException(), isNull);
  });

  testWidgets('changing Now Playing composition retires the Wave seek owner', (
    tester,
  ) async {
    await tester.runAsync(() => MusicScrubberStyle.wave.save(db));
    await pump(tester);
    final progress = find.byKey(const ValueKey('music-player-progress'));
    await tester.ensureVisible(progress);
    final gesture = await tester.startGesture(tester.getCenter(progress));
    await gesture.moveBy(const Offset(50, 0));
    await tester.pump();
    expect(tester.widget<Slider>(progress).value, isNot(30000));

    await tester.runAsync(() => MusicNowPlayingStyle.compact.save(db));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(player.sought, isNull);
    expect(tester.widget<Slider>(progress).value, 30000);

    await tester.ensureVisible(progress);
    await tester.tap(progress);
    await tester.pump();
    expect(player.sought, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an active pointer seek cannot carry into the next song',
      (tester) async {
    await pump(tester);
    final progress = find.byKey(const ValueKey('music-player-progress'));
    await tester.ensureVisible(progress);
    final rect = tester.getRect(progress);
    final gesture = await tester.startGesture(rect.center);
    await gesture.moveBy(const Offset(50, 0));
    await tester.pump();
    expect(player.sought, isNull);
    await player.seed(
        player.state.copyWith(currentlyPlaying: next, position: Duration.zero));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(player.sought, isNull);
    expect(tester.widget<Slider>(progress).value, 0);
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(390, 844), const Size(1024, 720)]) {
    testWidgets('Music skip feedback stays visible with its queue at $size',
        (tester) async {
      await pump(tester, size: size);
      await skipSponsor(tester);
      final locals =
          AppLocalizations.of(tester.element(find.byType(MusicPlayer)))!;
      final description = find.text(locals
          .sponsorSkippedCategory(locals.sponsorBlockCategoryMusicOffTopic));
      final action = find.text(locals.sponsorPlayOnce);
      expect(description, findsOneWidget);
      expect(tester.getSemantics(description).flagsCollection.isLiveRegion,
          isTrue);
      expect(
          tester
              .getSemantics(action)
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isTrue);
      if (find.byType(MusicQueue).evaluate().isEmpty) {
        await tap(tester, 'music-player-queue');
      }
      expect(find.byType(MusicQueue), findsOneWidget);
      expect(action.hitTestable(), findsOneWidget);
      await tester.tap(action);
      await tester.pump();
      expect(player.state.position, const Duration(seconds: 10));
      expect(action, findsNothing);
    });
  }

  testWidgets('Music TV can replay a focused SponsorBlock skip with Select',
      (tester) async {
    await pump(tester,
        size: const Size(960, 640), child: const MusicPlayer(television: true));
    await skipSponsor(tester);
    final action = find.text('Play once');
    final focus = Focus.of(tester.element(action));
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasPrimaryFocus, isTrue);
    await tester.pump(const Duration(seconds: 11));
    expect(action.hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(player.state.position, const Duration(seconds: 10));
    expect(action, findsNothing);
  });

  testWidgets('skip feedback persists through events and restarts its timeout',
      (tester) async {
    await pump(tester);
    await skipSponsor(tester);
    final action = find.text('Play once');
    await tester.pump(const Duration(seconds: 7));
    player.setEvent(const MediaEvent(state: MediaState.playing));
    await tester.pump();
    expect(action, findsOneWidget);
    await skipSponsor(tester, start: 40);
    await tester.pump(const Duration(seconds: 5));
    expect(action, findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    expect(action, findsNothing);
  });

  testWidgets('skip feedback clears for duplicate queue entries and disposal',
      (tester) async {
    final songs = assignPlaybackQueueIds([song, song]);
    await player.seed(
        player.state.copyWith(videos: songs, currentlyPlaying: songs.first));
    await pump(tester);
    await skipSponsor(tester);
    final action = find.text('Play once');
    expect(action, findsOneWidget);
    await player.seed(player.state.copyWith(currentlyPlaying: songs.last));
    await tester.pump();
    expect(action, findsNothing);
    await skipSponsor(tester);
    expect(action, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 11));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'duplicate song occurrences have separate selection and seek ownership',
      (tester) async {
    final songs = assignPlaybackQueueIds([song, next, song]);
    await player.seed(
        player.state.copyWith(videos: songs, currentlyPlaying: songs.first));
    await pump(tester, size: const Size(1024, 720));
    final oldSlider = tester
        .widget<Slider>(find.byKey(const ValueKey('music-player-progress')));
    oldSlider.onChanged!(120000);
    await player.seed(player.state
        .copyWith(currentlyPlaying: songs.last, position: Duration.zero));
    await tester.pump();
    oldSlider.onChangeEnd!(120000);
    expect(player.sought, isNull);
    final rows = tester
        .widgetList<ListTile>(find.descendant(
            of: find.byType(MusicQueue), matching: find.byType(ListTile)))
        .toList();
    expect(rows.where((row) => row.selected), hasLength(1));
    expect(rows.singleWhere((row) => row.selected).key,
        ValueKey('music-queue-${playbackQueueId(songs.last)}'));
    await tester.runAsync(
        () async => player.removeVideoFromQueue(playbackQueueId(songs.first)));
    await tester.pump();
    expect(player.state.videos.map(playbackQueueId),
        [playbackQueueId(songs[1]), playbackQueueId(songs.last)]);
    expect(player.state.currentlyPlaying, songs.last);
  });

  testWidgets('music can cancel its existing sleep timer', (tester) async {
    player.sleep(const SleepTimer(duration: Duration(minutes: 5)));
    await pump(tester);
    expect(player.state.hasTimer, isTrue);
    await tap(tester, 'music-player-sleep');
    expect(player.state.hasTimer, isFalse);
    expect(find.text('Cancel sleep timer'), findsNothing);
  });

  testWidgets('Music sleep fade is optional for each new timer',
      (tester) async {
    await pump(tester);
    final checkbox = find.byKey(const ValueKey('music-sleep-fade-out'));
    for (final mode in ['timed', 'endOfSong', 'trackCount']) {
      await tap(tester, 'music-player-sleep');
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(checkbox).value, isFalse);
      await tap(tester, 'music-sleep-fade-out');
      if (mode == 'trackCount') {
        await tap(tester, 'music-sleep-stop-after-tracks');
        expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);
      }
      if (mode == 'endOfSong') {
        await tap(tester, 'music-sleep-end-of-song');
      } else {
        await tester.tap(find.text('Set timer'));
      }
      await tester.pumpAndSettle();
      expect(player.lastSleepRequest, (mode, true));
      expect(player.state.hasTimer, isTrue);
      await tap(tester, 'music-player-sleep');
      expect(player.state.hasTimer, isFalse);
    }

    await tap(tester, 'music-player-sleep');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Set timer'));
    await tester.pumpAndSettle();
    expect(player.lastSleepRequest, ('timed', false));
    await tap(tester, 'music-player-sleep');
  });

  testWidgets('Music can set and cancel a track count sleep timer',
      (tester) async {
    await pump(tester);
    await tap(tester, 'music-player-sleep');
    await tester.pumpAndSettle();
    await tap(tester, 'music-sleep-stop-after-tracks');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-sleep-finish-song')), findsNothing);
    expect(
        find.text(
            'Each finished play counts, including repeats. Skips carry the count forward.'),
        findsOneWidget);
    final slider = tester
        .widget<Slider>(find.byKey(const ValueKey('music-sleep-track-count')));
    expect(slider.semanticFormatterCallback!(1), '1 track');
    slider.onChanged!(2);
    await tester.pump();
    await tester.tap(find.text('Set timer'));
    await tester.pumpAndSettle();
    expect(player.state.sleepTracksRemaining, 2);
    expect(find.text('2 tracks left'), findsOneWidget);

    await tester.runAsync(() async {
      player.setEvent(const MediaEvent(state: MediaState.completed));
    });
    expect(player.state.sleepTracksRemaining, 1);
    await tester.pump();
    await tester.pump();
    expect(find.text('1 track left'), findsOneWidget);
    await tap(tester, 'music-player-sleep');
    expect(player.state.sleepTracksRemaining, isNull);
    expect(player.state.hasTimer, isFalse);
    // Let the decoder's real-time stream notifications finish before painting.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.text('1 track left'), findsNothing);
  });

  testWidgets('Music sets finish-song sleep from the timed dialog',
      (tester) async {
    await pump(tester);
    player.setEvent(
        const MediaEvent(state: MediaState.playing, type: MediaEventType.play));
    await tap(tester, 'music-player-sleep');
    await tester.pumpAndSettle();
    final option = find.byKey(const ValueKey('music-sleep-finish-song'));
    expect(tester.widget<CheckboxListTile>(option).value, isFalse);
    await tester.ensureVisible(option);
    await tester.tap(option);
    await tester.pump();
    expect(tester.widget<CheckboxListTile>(option).value, isTrue);
    await tester.tap(find.text('Set timer'));
    await tester.pumpAndSettle();

    await tester.pump(const Duration(minutes: 30));
    expect(player.state.hasTimer, isTrue);
    expect(player.state.isPlaying, isTrue);
    player.setEvent(const MediaEvent(state: MediaState.completed));
    await tester.pump();
    expect(player.state.hasTimer, isFalse);
    expect(player.state.mediaCommand?.type, MediaCommandType.pause);
    expect(player.nextCalls, 0);
  });

  testWidgets(
      'sleep dialog Back preserves playback and End of song stops autoplay',
      (tester) async {
    await pump(tester);
    BackButtonInterceptor.add(player.handleBackButton,
        name: 'miniPlayer', zIndex: 2, ifNotYetIntercepted: true);
    await tap(tester, 'music-player-sleep');
    await tester.pumpAndSettle();
    final slider = tester
        .widget<Slider>(find.byKey(const ValueKey('music-sleep-duration')));
    expect((slider.min, slider.max, slider.divisions, slider.value),
        (5.0, 120.0, 23, 30.0));
    await pressAndroidBack(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(player.state.isMini, isFalse);
    expect(player.state.hasTimer, isFalse);

    await tap(tester, 'music-player-sleep');
    await tester.pumpAndSettle();
    await tap(tester, 'music-sleep-end-of-song');
    await tester.pumpAndSettle();
    expect(player.state.hasTimer, isTrue);
    player.setEvent(const MediaEvent(state: MediaState.completed));
    await tester.pump();
    expect(player.state.hasTimer, isFalse);
    expect(player.state.mediaCommand?.type, MediaCommandType.pause);
    expect(player.nextCalls, 0);
    expect(player.state.currentQueueId, playbackQueueId(song));
  });

  testWidgets(
      'Music Now Playing minimizes on a short header, artwork or Play flick',
      (tester) async {
    await tester.runAsync(() async {
      await db.upsertServer(
          const Server(url: 'https://instance.example', inUse: true));
      await app.initState();
    });
    final surface = LayoutBuilder(
        builder: (_, constraints) => Stack(children: [
              Player(constraints.maxHeight),
            ]));
    await tester.runAsync(() => pump(tester, child: surface));
    await tester.pumpAndSettle();
    final artwork = find.byKey(const ValueKey('music-player-artwork'));

    Future<void> flick(Finder region) async {
      expect(region.hitTestable(), findsOneWidget);
      await tester.fling(region, const Offset(0, 56), 1200);
      await tester.pumpAndSettle();
      expect(player.state.isMini, isTrue);
      await player.seed(player.state.copyWith(isMini: false, top: 0));
      await tester.pumpAndSettle();
    }

    await flick(find.byType(AppBar));
    await flick(artwork);
    tester.view.physicalSize = const Size(740, 420);
    await player
        .seed(player.state.copyWith(orientation: Orientation.landscape));
    await tester.pumpAndSettle();
    await flick(artwork);
    await flick(find.byKey(const ValueKey('music-player-play')));
    expect(tester.takeException(), isNull);
    await tester.runAsync(() async {
      final decoder = tester
          .element(find.byType(BlocBuilder<AudioPlayerCubit, AudioPlayerState>,
              skipOffstage: false))
          .read<AudioPlayerCubit>();
      final closed = decoder.stream.drain<void>();
      await tester.pumpWidget(const SizedBox.shrink());
      await closed.timeout(const Duration(seconds: 2));
    });
  });

  testWidgets('minimizing and expanding music keeps the mounted audio decoder',
      (tester) async {
    final queued = song.copyWith(
        videoThumbnails: [
          ImageObject('medium', '/vi/song/mqdefault.jpg', 320, 180)
        ],
        deArrowThumbnailUrl:
            'https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=song');
    await player.seed(player.state
        .copyWith(currentlyPlaying: queued, videos: [queued, next]));
    await tester.runAsync(
        () => pump(tester, child: const Stack(children: [Player(844)])));
    final audioBuilder = find.byType(
        BlocBuilder<AudioPlayerCubit, AudioPlayerState>,
        skipOffstage: false);
    final decoder = tester.element(audioBuilder).read<AudioPlayerCubit>();
    final native = decoder.audioPlayer;
    for (final mini in [true, false, true, false]) {
      await player.seed(player.state.copyWith(isMini: mini));
      await tester.pump(const Duration(milliseconds: 500));
      expect(
          tester.element(audioBuilder).read<AudioPlayerCubit>(), same(decoder));
      expect(decoder.audioPlayer, same(native));
      expect(decoder.isClosed, isFalse);
      expect(find.byType(PlayerControls, skipOffstage: false), findsNothing,
          reason:
              'Music owns the visible controls while the decoder is offstage');
      expect(
          find.descendant(
              of: audioBuilder,
              matching: find.byType(Thumbnail, skipOffstage: false),
              skipOffstage: false),
          findsNothing,
          reason: 'The hidden decoder must not fetch video or DeArrow artwork');
    }
    await tester.runAsync(() async {
      final closed = decoder.stream.drain<void>();
      await tester.pumpWidget(const SizedBox.shrink());
      await closed.timeout(const Duration(seconds: 2));
    });
    expect(decoder.isClosed, isTrue);
  });

  testWidgets('a held queue pull can be cancelled after the player closes',
      (tester) async {
    await pump(tester);
    final footer = find.byKey(const ValueKey('music-player-queue'));
    final drag = await tester.startGesture(tester.getCenter(footer));
    await drag.moveBy(const Offset(0, -35));
    await drag.moveBy(const Offset(0, -160));
    await tester.pump();
    expect(find.byType(MusicQueue), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('the app player preserves the open queue across device layouts',
      (tester) async {
    await tester.runAsync(() async {
      await db.upsertServer(
          const Server(url: 'https://instance.example', inUse: true));
      await app.initState();
    });
    final surface = LayoutBuilder(
        builder: (context, constraints) => Stack(children: [
              Player(constraints.maxHeight),
            ]));
    await tester.runAsync(() => pump(tester, child: surface));
    await tester.pumpAndSettle();
    await tap(tester, 'music-player-queue');
    final music = find.byType(MusicPlayer);
    final original = tester.state(music);
    final header = find.byKey(const ValueKey('music-queue-drag-header'));
    final drag = await tester.startGesture(tester.getCenter(header));
    await drag.moveBy(const Offset(0, 35));
    await drag.moveBy(const Offset(0, 130));
    await tester.pump();

    tester.view.physicalSize = const Size(1280, 720);
    await player
        .seed(player.state.copyWith(orientation: Orientation.landscape));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Now playing'), findsOneWidget);
    await drag.cancel();

    tester.view.physicalSize = const Size(390, 844);
    await player.seed(player.state.copyWith(orientation: Orientation.portrait));
    await tester.pumpAndSettle();
    expect(tester.state(music), same(original));
    expect(header.hitTestable(), findsOneWidget);
    expect(find.byType(MusicQueue), findsOneWidget);
    expect(player.state.currentlyPlaying, song);
    expect(tester.takeException(), isNull);
  });

  testWidgets('expanded Music keeps keyboard focus across viewport changes',
      (tester) async {
    // A downloaded catalog song keeps Share available without streaming media.
    final catalogSong =
        song.copyWith(videoId: 'FocusSong01', downloadPlaybackOnly: true);
    await tester.runAsync(() async {
      final initial = player.state
          .copyWith(videos: [catalogSong, next], currentlyPlaying: catalogSong);
      await player.close();
      player = _Player(initial, settings);
      await db.upsertServer(
          const Server(url: 'https://instance.example', inUse: true));
      await app.initState();
    });
    BackButtonInterceptor.add(player.handleBackButton,
        zIndex: 2, ifNotYetIntercepted: true);
    addTearDown(() => BackButtonInterceptor.remove(player.handleBackButton));
    final browsingFocus = FocusNode(debugLabel: 'Covered browsing search');
    addTearDown(browsingFocus.dispose);
    final surface = LayoutBuilder(
        builder: (context, constraints) => Stack(children: [
              Center(child: TextField(focusNode: browsingFocus)),
              Player(constraints.maxHeight),
            ]));
    await tester.runAsync(() => pump(tester, child: surface));
    final audioBuilder = find.byType(
        BlocBuilder<AudioPlayerCubit, AudioPlayerState>,
        skipOffstage: false);
    final decoder = tester.element(audioBuilder).read<AudioPlayerCubit>();
    try {
      for (final size in [
        const Size(390, 844),
        const Size(1280, 720),
        const Size(390, 844),
      ]) {
        await pump(tester, size: size, child: surface);
        await tester.pumpAndSettle();
        expect(tester.element(audioBuilder).read<AudioPlayerCubit>(),
            same(decoder));
        for (var index = 0; index < 32; index++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
          expect(browsingFocus.hasFocus, isFalse,
              reason: 'Expanded playback covers the browsing field at $size');
        }
        final shareIcon = find.byIcon(Icons.share);
        expect(shareIcon, findsOneWidget);
        Focus.of(tester.element(shareIcon)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(find.text('Share Invidious link'), findsOneWidget);
        await pressAndroidBack(tester);
        final wide = size.width == 1280;
        if (wide) {
          final selectQueue = find.byIcon(Icons.checklist_rounded);
          expect(selectQueue.hitTestable(), findsOneWidget);
          Focus.of(tester.element(selectQueue)).requestFocus();
          await tester.pump();
        } else {
          await tap(tester, 'music-player-queue');
          await tester.pumpAndSettle();
        }
        for (var index = 0; index < 12; index++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
          expect(browsingFocus.hasFocus, isFalse);
        }
        await pressAndroidBack(tester);
        if (wide) {
          expect(player.state.isMini, isTrue,
              reason: 'The persistent queue must not consume Android Back');
          player.showBigPlayer();
          await tester.pumpAndSettle();
          expect(player.state.isMini, isFalse);
        } else {
          expect(find.byType(MusicQueue), findsNothing);
        }
      }
      final minimize = find.byIcon(Icons.expand_more);
      Focus.of(tester.element(minimize)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(player.state.isMini, isTrue);
      browsingFocus.requestFocus();
      await tester.pump();
      expect(browsingFocus.hasFocus, isTrue,
          reason: 'Mini playback must release the browsing page');
      expect(
          tester.element(audioBuilder).read<AudioPlayerCubit>(), same(decoder));
      expect(tester.takeException(), isNull);
    } finally {
      await tester.runAsync(() async {
        final closed = decoder.stream.drain<void>();
        await tester.pumpWidget(const SizedBox.shrink());
        await closed.timeout(const Duration(seconds: 2));
      });
    }
  });

  testWidgets(
      'TV Music handles Select and queue Back without replacing its decoder',
      (tester) async {
    player.playlistError = StateError('next playlist page unavailable');
    // The parent supplies the displayed track. Leave the initial decoder input
    // empty so this UI test does not attempt to open a native media source.
    await tester.runAsync(() => pump(tester,
        size: const Size(1280, 720),
        child: Shortcuts(
          shortcuts: {
            LogicalKeySet(LogicalKeyboardKey.select): const ActivateIntent(),
          },
          child: MusicScreen.tvAudio(),
        )));
    await tester.pump();
    final audioBuilder =
        find.byType(BlocBuilder<AudioPlayerCubit, AudioPlayerState>);
    final decoder = tester.element(audioBuilder).read<AudioPlayerCubit>();
    final native = decoder.audioPlayer;
    expect(tester.widget<MusicPlayer>(find.byType(MusicPlayer)).television,
        isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(player.state.mediaCommand?.type, MediaCommandType.play);

    await tap(tester, 'music-player-queue');
    await tester.pumpAndSettle();
    expect(
        find.text('Could not load the rest of this playlist.'), findsOneWidget);
    final retry = find.text('Retry');
    expect(retry, findsOneWidget);
    await tester.ensureVisible(retry);
    await tester.pump();
    expect(tester.getRect(retry).bottom, lessThan(720));

    await tester.tap(retry);
    await tester.pump();
    expect(player.playlistRetries, 1);
    expect(retry, findsNothing);
    await pressAndroidBack(tester);
    expect(find.byType(MusicQueue), findsNothing);
    expect(find.byTooltip('Next song'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(MusicQueue), findsOneWidget,
        reason: 'Back returns remote focus to the queue button');
    await pressAndroidBack(tester);
    expect(
        tester.element(audioBuilder).read<AudioPlayerCubit>(), same(decoder));
    expect(decoder.audioPlayer, same(native));
    expect(tester.takeException(), isNull);
    await tester.runAsync(() async {
      final closed = decoder.stream.drain<void>();
      await tester.pumpWidget(const SizedBox.shrink());
      await closed.timeout(const Duration(seconds: 2));
    });
    expect(decoder.isClosed, isTrue);
  });
}
