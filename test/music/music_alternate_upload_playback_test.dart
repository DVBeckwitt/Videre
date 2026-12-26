import 'dart:async';
import 'dart:convert';

import 'package:audio_session/audio_session.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/models/music_version_origin.dart';
import 'package:clipious/music/models/ranked_music_chart.dart';
import 'package:clipious/music/services/invidious_music_catalog_service.dart';
import 'package:clipious/music/services/music_availability_history.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_chart_playback.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/services/music_playlist_versions.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/manual_music_preparation.dart';
import 'package:clipious/player/models/music_selection_feedback.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/playlists/services/playlist_progress.dart';
import 'package:clipious/search/models/search_results.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/models/music_unavailable_song_action.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/video_chapter.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart'
    show AndroidMediaFailure, PlayerException;

import '../player/held_music_preparer.dart';
import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

const _server = Server(url: 'https://instance.example', id: 'account');
const _backup = Server(url: 'https://backup.example', id: 'backup', name: 'B');
const _song = Video(
  videoId: 'original_01',
  title: 'First light',
  author: 'Artist - Topic',
  authorId: 'UC0123456789012345678901',
  lengthSeconds: 180,
  musicMetadata: MusicMetadata(title: 'First light', artist: 'Artist'),
);
const _otherId = 'alternate01';

class _Service extends Service {
  final alternateRows = <Video>[];
  final alternateDetails = <String>[];
  int alternateSearches = 0;

  @override
  Future<SearchResults> searchMusic(String query, SearchType type,
      Server server, Future<void> Function() beforeRequest) async {
    await beforeRequest();
    alternateSearches++;
    return SearchResults()..videos = alternateRows;
  }

  @override
  Future<Video> getCatalogSongVideo(
      String videoId,
      Server server,
      VideoLoadObserver? observer,
      Future<void> Function() beforeRequest) async {
    await beforeRequest();
    alternateDetails.add(videoId);
    return alternateRows.firstWhere((row) => row.videoId == videoId);
  }

  final metadata = <String>[];
  final metadataAccounts = <String>[];
  BackendPlayback? lastMetadataRoute;
  final sponsors = <String>[];
  final backups = <String>[];
  Completer<List<SponsorSegment>>? pendingOriginal;
  Object failure = InvidiousServiceError('Video unavailable',
      statusCode: 404, errorCode: 'Video unavailable');
  Video? loaded;
  final loadedFor = <String, Video>{};

  @override
  Future<Video> getMusicVideo(String videoId,
      {Server? serverOverride,
      void Function(BackendPlayback)? onBackendRequest,
      VideoLoadObserver? loadObserver}) async {
    final selected = await db.getCurrentlySelectedServer();
    return _request(videoId, BackendPlayback(selected), onBackendRequest);
  }

  @override
  Future<Video> getActivityVideo(String videoId, ActivityInstanceRoute route,
      {void Function(BackendPlayback)? onBackendRequest,
      VideoLoadObserver? loadObserver}) async {
    return _request(videoId,
        BackendPlayback(route.primary, activityRoute: route), onBackendRequest);
  }

  Video _request(String videoId, BackendPlayback request,
      void Function(BackendPlayback)? onBackendRequest) {
    metadata.add(videoId);
    metadataAccounts.add(request.server.accountId);
    lastMetadataRoute = request;
    onBackendRequest?.call(request);
    if (loadedFor[videoId] ?? loaded case final video?) return video;
    throw failure;
  }

  @override
  Future<Video?> fetchRecordingOnSavedBackup(Video original,
      {required Server primary,
      required Server target,
      required bool Function() isCurrent}) async {
    if (!isCurrent()) return null;
    final request = original.playbackConnection!;
    expect(request, same(lastMetadataRoute));
    expect(request.preferredServer, primary);
    expect(request.isAdmitted(db), isTrue);
    final connection = request.activityRoute == null
        ? BackendPlayback.instanceFallback(primary, target)
        : request.nextInstance(target);
    expect(connection.isAdmitted(db), isTrue);
    backups.add(original.videoId);
    return original.copyWith(
        playbackConnection: connection,
        playbackSourceId: Object(),
        adaptiveFormats: [],
        formatStreams: []);
  }

  @override
  Future<List<SponsorSegment>> getSponsorSegments(
      String videoId, List<SponsorSegmentType> categories) async {
    sponsors.add(videoId);
    if (videoId == _song.videoId && pendingOriginal != null) {
      return pendingOriginal!.future;
    }
    return [
      SponsorSegment('skip', videoId == _otherId ? [10, 14] : [0, 8],
          SponsorSegmentType.sponsor)
    ];
  }
}

class _CandidatePreparer extends HeldMusicPreparer {
  final attempts = <Video>[];
  final secondStarted = Completer<void>();

  @override
  Future<bool> prepareMusicSelection(
      IdedVideo entry, Duration startAt, bool Function() isCurrent,
      {bool skipDownload = false,
      void Function(ManualMusicSourceFailure)? onSourceFailure}) {
    attempts.add(entry as Video);
    if (attempts.length == 2) secondStarted.complete();
    return super.prepareMusicSelection(entry, startAt, isCurrent,
        skipDownload: skipDownload, onSourceFailure: onSourceFailure);
  }
}

class _Catalog extends MusicCatalogService {
  final requests = <Video>[];
  final exactRequests = <Video>[];
  final chartCopies = <MusicTrack>[];
  final savedRequests = <(String, Server)>[];
  FutureOr<Video?> Function()? preferred;
  late MusicAlternateUploadResult result;

  @override
  Future<List<MusicTrack>> searchRankedChartCandidates(
          String query, bool Function() isCurrent,
          {required bool Function(MusicTrack) isPlausible,
          MusicChartSearchPage? listings,
          bool Function(MusicTrack)? isPreferred,
          required Comparator<MusicTrack> compare}) async =>
      chartCopies.where(isPlausible).toList();

  @override
  Future<MusicAlternateUploadResult> prepareSavedSong(Video original,
      {required Server expectedServer,
      required bool Function() isCurrent}) async {
    savedRequests.add((original.videoId, expectedServer));
    final upload = await preferred?.call();
    return upload == null
        ? const MusicAlternateUploadResult(MusicAlternateUploadStatus.exhausted)
        : MusicAlternateUploadResult(MusicAlternateUploadStatus.ready,
            automatic: upload);
  }

  @override
  Future<MusicAlternateUploadResult> prepareAlternateUpload(Video original,
      {required bool Function() isCurrent, Server? expectedServer}) async {
    requests.add(original);
    return result;
  }

  @override
  Future<MusicAlternateUploadResult> prepareSameRecordingUpload(Video original,
      {required bool Function() isCurrent,
      required Server expectedServer}) async {
    exactRequests.add(original);
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Service api;
  late _Catalog catalog;
  late Service previousService;
  late MusicCatalogService previousCatalog;
  late TestPlayerCubit player;
  late TestSettingsCubit settings;
  late TestAppCubit app;
  late Video alternate;

  setUp(() async {
    app_main.isTv = true;
    previousService = service;
    previousCatalog = musicCatalogService;
    service = api = _Service();
    musicCatalogService = catalog = _Catalog();
    db = await createPlayerTestDatabase();
    await db.saveSetting(SettingsValue(useSponsorBlockSettingName, 'true'));
    await db.upsertServer(_server);
    await db.useServer(_server);
    final selected = await db.getCurrentlySelectedServer();
    app = TestAppCubit(AppState(0, selected, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    player = TestPlayerCubit(PlayerState.init(null), settings);
    player.audioSession = await AudioSession.instance;
    final stream = AdaptiveFormat(
        null,
        '128000',
        null,
        'https://instance.example/videoplayback?id=$_otherId&itag=140',
        '140',
        'audio/mp4',
        '12345',
        '1700000000',
        'RECTANGULAR',
        'm4a',
        'aac',
        null,
        null);
    alternate = _song.copyWith(
        videoId: _otherId,
        title: 'First light (Official audio)',
        lengthSeconds: 181,
        musicMetadata: null,
        genre: 'Music',
        playbackSourceId: Object(),
        playbackConnection: BackendPlayback(selected),
        adaptiveFormats: [stream],
        formatStreams: []);
    catalog.result = MusicAlternateUploadResult(
        MusicAlternateUploadStatus.ready,
        automatic: alternate);
  });

  tearDown(() async {
    final pending = api.pendingOriginal;
    if (pending != null && !pending.isCompleted) pending.complete([]);
    await player.close();
    await settings.close();
    await app.close();
    api.httpClient.close();
    musicCatalogService = previousCatalog;
    service = previousService;
    await db.close();
    app_main.isTv = false;
  });

  const occurrence = MusicSelectionOccurrence(
      source: 'topic artist', id: 'public song', title: 'First light');

  Future<void> playTapped(Video video) => player.selectMusicOccurrence(
      occurrence, (_) => player.playMusicResultSong(video));

  Future<void> seedActiveQueue() async {
    final current = _song.copyWith(
        videoId: 'current0001', formatStreams: [], adaptiveFormats: []);
    final next = current.copyWith(videoId: 'upcoming001');
    await player.playMusicCollectionQueue([current, next], queueTitle: 'Queue');
  }

  group('saved song playback', () {
    final row = _song.copyWith(author: 'Artist', isListed: true);
    late MusicLibraryService library;
    late Server server;
    Video playable(Video song) => song.copyWith(
            playbackConnection: BackendPlayback(server),
            playbackSourceId: Object(),
            formatStreams: [],
            adaptiveFormats: [
              AdaptiveFormat.fromJson({
                ...alternate.adaptiveFormats!.single.toJson(),
                'url':
                    '${server.url}/videoplayback?id=${song.videoId}&itag=140',
              })
            ]);
    Video preferred(String id) => playable(alternate.copyWith(
        videoId: id, isListed: true, musicMetadata: row.musicMetadata));
    Future<void> like(Video song) =>
        library.setSongLiked(MusicLibraryEntry.song(song), liked: true);
    Future<void> playLiked() =>
        player.playVideo([library.likedSongs.single.toVideo()],
            fromMusic: true, audio: true, startIndex: 0);

    setUp(() async {
      library = MusicLibraryService.forProfile(db, db.profileId);
      server = await db.getCurrentlySelectedServer();
      api.loadedFor[row.videoId] = playable(row);
      catalog.preferred = () => preferred(_otherId);
    });

    test('each play chooses a fresh upload without changing the like',
        () async {
      await like(row);
      for (final id in [_otherId, 'alternate02']) {
        catalog.preferred = () => preferred(id);
        await playLiked();
        final selected = player.state.currentlyPlaying!;
        expect(selected.videoId, row.videoId);
        expect(musicTimelineId(selected), id);
        expect(selected.adaptiveFormats!.single.url, contains('id=$id&'));
        player.reportMusicUploadProgress(selected);
        if (id == _otherId) {
          player.hide();
          await player.stream
              .firstWhere((state) => state.isHidden)
              .timeout(const Duration(seconds: 3));
        }
        expect(library.likedSongs.single.id, row.videoId);
      }
      expect(catalog.savedRequests,
          [(row.videoId, server), (row.videoId, server)]);
      expect(catalog.requests, isEmpty);
    });

    for (final local in [true, false]) {
      test('playlist keeps its exact duplicate and original IDs: local=$local',
          () async {
        final id = local
            ? await api.createLocalPlaylistWithEntries('Saved', [row, row])
            : 'PLsaved';
        final reference = PlaylistReference(
            kind: local ? PlaylistSourceKind.local : PlaylistSourceKind.public,
            playlistId: id!,
            profileId: db.profileId);
        List<Video> rows() => local
            ? api
                .getLocalPlaylists()
                .singleWhere((p) => p.playlistId == id)
                .videos
            : [row.copyWith(indexId: 'a'), row.copyWith(indexId: 'b')];
        final ids =
            assignPlaylistEntryIds(rows()).map(playbackQueueId).toList();
        await player.playPlaylist(rows(),
            reference: reference, fromMusic: true, audio: true, startIndex: 1);
        final selected = player.state.currentlyPlaying!;
        expect(catalog.savedRequests, [(row.videoId, server)]);
        expect(musicTimelineId(selected), _otherId);
        expect(player.state.currentQueueId, ids.last);
        expect(player.state.videos.map(playbackQueueId), ids);
        player.reportMusicUploadProgress(selected);
        await player.saveProgress(22);
        expect(rows().map((v) => v.videoId), [row.videoId, row.videoId]);
        expect(
            MusicPlaylistVersions(db)
                .forPlayback(reference, rows().last)
                .videoId,
            row.videoId);
      });
    }

    test('decoder rejection falls back to the already resolved original',
        () async {
      await like(row);
      await playLiked();
      final selected = player.state.currentlyPlaying!;
      expect(musicTimelineId(selected), _otherId);
      expect(
          await player.recoverMusicUpload(selected, api.failure,
              isCurrent: () => true),
          isTrue);
      expect(musicTimelineId(player.state.currentlyPlaying!), row.videoId);
      expect(api.metadata, [row.videoId]);
      expect(catalog.savedRequests, hasLength(1));
      expect(catalog.requests, isEmpty);
    });

    test('an imported duration cannot override fresh recording details',
        () async {
      await like(row);
      api.loadedFor[row.videoId] = playable(row.copyWith(lengthSeconds: 260));
      await playLiked();
      expect(catalog.savedRequests, hasLength(1));
      expect(musicTimelineId(player.state.currentlyPlaying!), row.videoId);
      expect(player.state.currentlyPlaying!.lengthSeconds, 260);
    });

    test('an empty lookup leaves a healthy original playable', () async {
      await like(row);
      catalog.preferred = () => null;
      await playLiked();
      expect(catalog.savedRequests, [(row.videoId, server)]);
      expect(musicTimelineId(player.state.currentlyPlaying!), row.videoId);
      expect(catalog.requests, isEmpty);
    });

    test('an ID-only import keeps the song details learned from its instance',
        () async {
      await library.setSongLiked(
          MusicLibraryEntry(
              kind: MusicLibraryKind.song, id: row.videoId, title: row.videoId),
          liked: true);
      await playLiked();
      expect(catalog.savedRequests, [(row.videoId, server)]);
      final selected = player.state.currentlyPlaying!;
      expect(musicTimelineId(selected), _otherId);
      expect(selected.videoId, row.videoId);
      expect(selected.musicMetadata?.title, row.title);
      expect(selected.musicMetadata?.artist, row.author);
    });

    test('a late lookup cannot replace a more recent selection', () async {
      await like(row);
      final started = Completer<void>();
      final held = Completer<Video>();
      catalog.preferred = () {
        started.complete();
        return held.future;
      };
      final opening = playLiked();
      final newer = row.copyWith(videoId: 'nextSong001');
      api.loadedFor[newer.videoId] = playable(newer);
      try {
        await started.future.timeout(const Duration(seconds: 2));
        await playTapped(newer);
      } finally {
        held.complete(preferred(_otherId));
        await opening;
      }
      expect(musicTimelineId(player.state.currentlyPlaying!), newer.videoId);
      expect(catalog.savedRequests, [(row.videoId, server)]);
    });

    for (final guard in ['unsaved', 'unlisted', 'pinned', 'skip', 'device']) {
      test('$guard rows never dispatch a saved song lookup', () async {
        final song = switch (guard) {
          'unlisted' => row.copyWith(
              isListed: false,
              watchSource: WatchVideoAccount.fromServer(server)),
          'pinned' => row.copyWith(
              musicMetadata: row.musicMetadata!
                  .withVersionOrigin(const MusicVersionOrigin.manual())),
          'device' => row.copyWith(videoId: 'device:${'a' * 64}'),
          _ => row,
        };
        if (guard != 'unsaved') await like(song);
        if (guard == 'skip') {
          await settings
              .setMusicUnavailableSongAction(MusicUnavailableSongAction.skip);
        }
        api.loadedFor[song.videoId] = playable(song);
        await player.playVideo([song], audio: true, fromMusic: true);
        expect(catalog.savedRequests, isEmpty);
        if (guard == 'device') {
          expect(api.metadata, isEmpty);
        } else {
          expect(musicTimelineId(player.state.currentlyPlaying!), song.videoId);
        }
      });
    }
  });

  test('a public Music tap replaces a confirmed unavailable HTTP 500 upload',
      () async {
    api.failure = InvidiousServiceError('Request failed with HTTP 500',
        statusCode: 500, errorCode: 'This video is unavailable');
    await playTapped(_song.copyWith(isListed: true));

    expect(api.metadata, [_song.videoId]);
    expect(catalog.requests.single.videoId, _song.videoId);
    final playing = player.state.currentlyPlaying!;
    expect(playing.videoId, _song.videoId);
    expect(musicTimelineId(playing), _otherId);
    player.setEvent(const MediaEvent(state: MediaState.ready));
    expect(player.musicSelectionFeedback.value, isNull);
  });

  test('chart recovery rejects a fresh multi-song chapter list', () async {
    const chart =
        MusicChartEntry(title: 'First light', artist: 'Artist', rank: 1);
    for (final id in [_song.videoId, _otherId]) {
      catalog.chartCopies.add(MusicTrack(
          videoId: id,
          title: chart.title,
          artists: [chart.artist],
          isArtTrack: true,
          isListed: true));
    }
    final proof = MusicRecommendationPlayability.installForTesting(db,
        preflight: (_, __, ___) async => true);
    await proof.filter(catalog.chartCopies, toVideo: (song) => song.toVideo());
    final chartPlayer =
        MusicChartPreparation.forProfile(db, db.profileId, catalog);
    final selection = (await chartPlayer.playbackCandidates(chart,
            preferred: catalog.chartCopies.first.toVideo(),
            isCurrent: () => true))
        .first;
    expect(
        chartPlayer.recoveryEquivalents(selection)!.single.videoId, _otherId);
    api.loadedFor[_otherId] = alternate.copyWith(isListed: true, chapters: [
      for (var i = 0; i < 3; i++)
        VideoChapter(
            title: 'Artist $i - Song $i', start: Duration(seconds: 60 * i))
    ]);
    await seedActiveQueue();
    final previous = player.state;
    await playTapped(selection);
    expect(api.metadata, [_song.videoId, _otherId]);
    expect(player.state.currentlyPlaying, same(previous.currentlyPlaying));
    expect(player.state.playQueue, orderedEquals(previous.playQueue));
    expect(catalog.requests, isEmpty);

    await playTapped(catalog.chartCopies.last.toVideo());
    expect(player.state.currentlyPlaying?.videoId, _otherId);
    expect(player.state.currentlyPlaying?.chapters, hasLength(3));
  });

  test('public Topic 404 preserves the queue and can try B exactly once',
      () async {
    await db.upsertServer(_backup);
    await PlaybackInstanceFallback.save(db, _backup.accountId);
    await seedActiveQueue();
    final before = player.state;
    api.failure = InvidiousServiceError('Not Found',
        statusCode: 404, responseWasHtml: true);
    await playTapped(_song.copyWith(isListed: true));

    final failed = player.musicSelectionFeedback.value!;
    expect(failed.failure?.stage, RecordingFailureStage.metadata);
    expect(failed.failure?.error, api.failure);
    expect(failed.backup?.accountId, _backup.accountId);
    expect(player.state.currentQueueId, before.currentQueueId);
    expect(player.state.playQueue, orderedEquals(before.playQueue));
    expect(api.metadata, [_song.videoId]);
    expect(api.backups, isEmpty);
    expect(catalog.requests, isEmpty);

    await Future.wait([
      player.tryMusicSelectionBackup(failed),
      player.tryMusicSelectionBackup(failed),
    ]);
    expect(api.metadata, [_song.videoId]);
    expect(api.backups, [_song.videoId]);
    expect(player.state.currentlyPlaying?.videoId, _song.videoId);
    expect(player.state.currentlyPlaying?.playbackConnection?.server.accountId,
        _backup.accountId);
    expect(
        (await db.getCurrentlySelectedServer()).accountId, _server.accountId);
  });

  test('a Music 404 grants the configured backup from the failed first choice',
      () async {
    const musicFirst = Server(url: 'https://music-first.example', id: 'first');
    const legacy = Server(url: 'https://legacy.example', id: 'legacy');
    for (final account in [musicFirst, legacy, _backup]) {
      await db.upsertServer(account);
    }
    await PlaybackInstanceFallback.save(db, legacy.accountId);
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.music,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(musicFirst),
            backups: [InstanceActivityPreferences.choiceId(_backup)]));
    api.failure = InvidiousServiceError('Not Found', statusCode: 404);

    await playTapped(_song.copyWith(isListed: true));
    final failed = player.musicSelectionFeedback.value!;
    expect(failed.failure?.instance?.accountId, musicFirst.accountId);
    expect(failed.backup?.accountId, _backup.accountId);
    expect(api.metadataAccounts, [musicFirst.accountId]);
    expect(api.backups, isEmpty);

    await player.tryMusicSelectionBackup(failed);
    expect(api.metadataAccounts, [musicFirst.accountId]);
    expect(api.backups, [_song.videoId]);
    expect(player.state.currentlyPlaying?.playbackConnection?.server.accountId,
        _backup.accountId);
    expect(
        (await db.getCurrentlySelectedServer()).accountId, _server.accountId);
  });

  test(
      'known-public recording excludes a listing bound to its original account',
      () {
    final listed = _song.copyWith(isListed: true);
    expect(isKnownPublicRecording(listed), isTrue);
    expect(isKnownPublicRecording(WatchVideoSelection.bind(listed, _server)),
        isFalse);
    expect(isKnownPublicRecording(listed.copyWith(videoId: 'device:test')),
        isFalse);
  });

  test('an unknown ID and private placeholder stay on A and can retry',
      () async {
    await db.upsertServer(_backup);
    await PlaybackInstanceFallback.save(db, _backup.accountId);
    api.failure = InvidiousServiceError('Not Found', statusCode: 404);
    await playTapped(_song);
    final unknown = player.musicSelectionFeedback.value!;
    expect(unknown.backup, isNull);
    expect(unknown.failure?.error, api.failure);
    expect(api.backups, isEmpty);

    api.failure = PrivateRecordingPlaceholder(200);
    await player.retryMusicSelection(unknown);
    final private = player.musicSelectionFeedback.value!;
    expect(private.backup, isNull);
    expect(isPrivateRecordingPlaceholder(private.failure!.error), isTrue);
    expect(catalog.requests, isEmpty);
    expect(api.metadata, [_song.videoId, _song.videoId]);
  });

  test('failed audio preparation preserves the live queue and identifies audio',
      () async {
    await seedActiveQueue();
    final before = player.state;
    final selected = await db.getCurrentlySelectedServer();
    api.loaded = _song.copyWith(
        formatStreams: [],
        adaptiveFormats: [],
        playbackConnection: BackendPlayback(selected));
    final preparer = HeldMusicPreparer();
    player.manualMusicPreparer = preparer;
    final opening = playTapped(_song.copyWith(isListed: true));
    await preparer.started.future.timeout(const Duration(seconds: 3));
    final mediaFailure = StateError('Missing media file');
    preparer.sourceFailureCallbacks[_song.videoId]!(
        ManualMusicSourceFailure(mediaFailure));
    preparer.requests[_song.videoId]!.complete(false);
    await opening;
    final failed = player.musicSelectionFeedback.value!;
    expect(failed.failure?.stage, RecordingFailureStage.audio);
    expect(failed.failure?.error, mediaFailure);
    expect(failed.backup, isNull);
    expect(player.state.currentQueueId, before.currentQueueId);
    expect(player.state.playQueue, orderedEquals(before.playQueue));
  });

  for (final lateOriginal in [false, true]) {
    test(
        'playlist recovery preserves the selected duplicate and ignores '
        '${lateOriginal ? 'late' : 'cached'} original skips', () async {
      final id =
          await api.createLocalPlaylistWithEntries('Morning', [_song, _song]);
      final playlist =
          api.getLocalPlaylists().singleWhere((row) => row.playlistId == id);
      final reference = PlaylistReference.forPlaylist(playlist, db);
      final occurrences = playlist.videos.map(playbackQueueId).toList();
      expect(occurrences.toSet(), hasLength(2));
      if (lateOriginal) api.pendingOriginal = Completer<List<SponsorSegment>>();
      final originalSponsors = player.prepareSponsorSegments(_song.videoId);
      if (!lateOriginal) await originalSponsors;
      await player.playPlaylist(playlist.videos,
          reference: reference, fromMusic: true, audio: true, startIndex: 1);
      if (lateOriginal) {
        api.pendingOriginal!.complete([
          SponsorSegment('skip', [0, 8], SponsorSegmentType.sponsor)
        ]);
        await originalSponsors;
      }

      final playing = player.state.currentlyPlaying!;
      expect(playing.videoId, _song.videoId);
      expect(playing.queueEntryId, occurrences.last);
      expect(playing.musicMetadata?.toJson(), _song.musicMetadata!.toJson());
      expect(playing.lengthSeconds, alternate.lengthSeconds);
      expect(player.state.currentQueueId, occurrences.last);
      expect((playing.playbackSourceId as MusicAlternateUpload).upload.videoId,
          _otherId);
      expect(player.state.playedVideos, [occurrences.first]);
      expect(player.state.videos.map(playbackQueueId), occurrences);
      expect(
          player.state.videos.every((entry) => entry.playbackSourceId == null),
          isTrue);
      expect(player.playlistReference, reference);
      expect(player.currentLocalPlaylistEntry?.indexId,
          playlist.videos.last.indexId);
      expect(
          jsonEncode(api
              .getLocalPlaylists()
              .singleWhere((row) => row.playlistId == id)
              .videos),
          jsonEncode(playlist.videos));
      expect(api.metadata, [_song.videoId]);
      expect(catalog.requests.single.videoId, _song.videoId);
      expect(api.sponsors.toSet(), {_song.videoId, _otherId});
      expect(player.state.startAt, Duration.zero);
      expect(player.state.sponsorSegments.map((s) => (s.first, s.last)),
          [(10000, 14000)]);
      await player.onProgress(const Duration(seconds: 11));
      expect(player.state.mediaCommand?.type, MediaCommandType.seek);
      expect(player.state.mediaCommand?.value, const Duration(seconds: 14));
    });
  }

  for (final local in [false, true]) {
    test(
        'automatic playback keeps the liked song and playlist resume: local=$local',
        () async {
      final row = _song.copyWith(isListed: true);
      final library = MusicLibraryService.forProfile(db, db.profileId);
      final savedSong = MusicLibraryEntry.song(row);
      await library.save(savedSong);
      await library.setSongLiked(savedSong, liked: true);
      final id = local
          ? await api.createLocalPlaylistWithEntries('Morning', [row, row])
          : null;
      final reference = PlaylistReference(
          kind: local ? PlaylistSourceKind.local : PlaylistSourceKind.public,
          playlistId: id ?? 'PLmorning',
          profileId: db.profileId);
      List<Video> source() => local
          ? api
              .getLocalPlaylists()
              .singleWhere((p) => p.playlistId == id)
              .videos
          : [row.copyWith(indexId: 'first'), row.copyWith(indexId: 'second')];
      final rows = source();
      final occurrences = assignPlaylistEntryIds(rows).map(playbackQueueId);
      final cursor = MusicAlternateUploadCursor(
          (_) => fail('Playback already advanced on the first match'));
      catalog.result = MusicAlternateUploadResult(
          MusicAlternateUploadStatus.ready,
          automatic: alternate,
          remainingCandidates: cursor);
      await player.playPlaylist(rows,
          reference: reference, fromMusic: true, audio: true, startIndex: 1);
      final selected = player.state.currentlyPlaying!;
      expect(selected.videoId, row.videoId);
      expect((selected.playbackSourceId as MusicAlternateUpload).upload.videoId,
          _otherId);
      expect(cursor.hasNext, isTrue);
      player.reportMusicUploadProgress(selected);
      expect(cursor.hasNext, isFalse);
      final availability = MusicAvailabilityHistory.forConnection(
          db, await db.getCurrentlySelectedServer());
      expect(availability.recentlyPlayed(_otherId), isTrue);
      await player.saveProgress(37);
      expect(library.savedSong(row.videoId), isNotNull);
      expect(library.savedSong(_otherId), isNull);
      expect(library.likedSongs.map((song) => song.id), [row.videoId]);
      expect(
          source().map((entry) => entry.videoId), [row.videoId, row.videoId]);
      expect(
          assignPlaylistEntryIds(source()).map(playbackQueueId), occurrences);
      expect(
          MusicPlaylistVersions(db).forPlayback(reference, rows.last).videoId,
          row.videoId);
      final progress = PlaylistProgressService.forProfile(db, db.profileId);
      final saved = progress.get(reference)!;
      final target = saved.resolve(source())!;
      expect(target.index, 1);
      expect(
          progress.resumePosition(saved, target), const Duration(seconds: 37));
      expect(db.getVideoPlaybackProgress(row.videoId).resumePosition(),
          const Duration(seconds: 37));
    });
  }

  for (final local in [true, false]) {
    test(
        'legacy missing replacement reopens the original without rewriting: local=$local',
        () async {
      final row = _song.copyWith(isListed: true);
      final other = row.copyWith(videoId: _otherId);
      final legacy = other.copyWith(
          musicMetadata: row.musicMetadata!.withVersionOrigin(
              MusicVersionOrigin.automatic(row.videoId, publiclyListed: true)));
      final id = local
          ? await api
              .createLocalPlaylistWithEntries('Return', [row, other, legacy])
          : 'PLreturn';
      final reference = PlaylistReference(
          kind: local ? PlaylistSourceKind.local : PlaylistSourceKind.public,
          playlistId: id!,
          profileId: db.profileId);
      List<Video> rows() => local
          ? api
              .getLocalPlaylists()
              .singleWhere((p) => p.playlistId == id)
              .videos
          : [
              row.copyWith(index: 0),
              other.copyWith(index: 1),
              row.copyWith(index: 2)
            ];
      final versions = MusicPlaylistVersions(db);
      if (!local) {
        await versions.remember(reference, rows().last, legacy,
            playedId: row.videoId, isCurrent: () => true);
      }

      String selected() => versions.forPlayback(reference, rows().last).videoId;
      final queueIds =
          assignPlaylistEntryIds(rows()).map(playbackQueueId).toList();
      expect(selected(), _otherId);
      final admitted = BackendPlayback(await db.getCurrentlySelectedServer());
      api.loadedFor[row.videoId] = row.copyWith(
          playbackConnection: admitted,
          adaptiveFormats: alternate.adaptiveFormats,
          formatStreams: [],
          playbackSourceId: Object());
      await player.playPlaylist(rows(),
          reference: reference, startIndex: 2, fromMusic: true);
      final recovered = player.state.currentlyPlaying!;
      expect(api.metadata, [_otherId, row.videoId]);
      expect(catalog.requests, isEmpty);
      expect(musicTimelineId(recovered), row.videoId);
      expect(selected(), _otherId);
      player.reportMusicUploadProgress(recovered);
      await player.saveProgress(37);
      expect(selected(), _otherId);
      expect(rows()[1].videoId, _otherId);
      expect(assignPlaylistEntryIds(rows()).map(playbackQueueId), queueIds);
    });
  }

  test('temporary failure of the restored original uses the exact-copy lookup',
      () async {
    final original = _song.copyWith(isListed: true);
    final legacy = original.copyWith(
        videoId: _otherId,
        musicMetadata: original.musicMetadata!.withVersionOrigin(
            MusicVersionOrigin.automatic(original.videoId,
                publiclyListed: true)));
    final server = await db.getCurrentlySelectedServer();
    api.loadedFor[original.videoId] = original.copyWith(
        playbackConnection: BackendPlayback(server),
        adaptiveFormats: alternate.adaptiveFormats,
        formatStreams: [],
        playbackSourceId: Object());
    await player.playVideo([legacy], audio: true, fromMusic: true);
    final restored = player.state.currentlyPlaying!;
    expect(musicTimelineId(restored), original.videoId);
    expect(catalog.requests, isEmpty);
    player.setEvent(
        const MediaEvent(state: MediaState.playing, type: MediaEventType.play));
    catalog.result =
        const MusicAlternateUploadResult(MusicAlternateUploadStatus.exhausted);
    final invalid = PlayerException(1, 'Invalid progressive media', 0,
        androidMediaFailure: AndroidMediaFailure.invalidProgressiveMedia);
    expect(
        await player.recoverMusicUpload(restored, invalid,
            isCurrent: () => true),
        isFalse);
    expect(catalog.exactRequests.map((song) => song.videoId), [_otherId]);
    expect(catalog.requests, isEmpty);
  });

  for (final pinned in [true, false]) {
    test(
        'manual and foreign original identities stay protected: pinned=$pinned',
        () async {
      final version = pinned
          ? const MusicVersionOrigin.manual()
          : MusicVersionOrigin.automatic(_song.videoId,
              publiclyListed: false,
              account: WatchVideoAccount.fromServer(_backup));
      final row = _song.copyWith(
          videoId: _otherId,
          isListed: true,
          musicMetadata: _song.musicMetadata!.withVersionOrigin(version));
      catalog.result = const MusicAlternateUploadResult(
          MusicAlternateUploadStatus.exhausted);
      await playTapped(row);
      expect(api.metadata, [_otherId]);
      expect(catalog.requests.map((video) => video.videoId),
          pinned ? isEmpty : [_otherId]);
    });
  }

  test('only foreground progress commits a confirmed user-selected version',
      () async {
    final library = MusicLibraryService.forProfile(db, db.profileId);
    final song = MusicLibraryEntry.song(_song);
    await library.save(song);
    await library.setSongLiked(song, liked: true);
    final id =
        await api.createLocalPlaylistWithEntries('Morning', [_song, _song]);
    List<Video> rows() => api
        .getLocalPlaylists()
        .singleWhere((playlist) => playlist.playlistId == id)
        .videos;
    final ids = rows().map((r) => r.indexId).toList();
    final chosen =
        MusicAlternateUpload(alternate, confident: true, userSelected: true)
            .playbackFor(_song);
    await player.playVideo([chosen], fromMusic: true, audio: true);
    final selected = player.state.currentlyPlaying!;
    expect(selected.playbackSourceId, same(chosen.playbackSourceId));
    player.reportMusicUploadReady(selected);
    // just_audio can optimistically announce playing before Android grants focus.
    player.setEvent(
        const MediaEvent(type: MediaEventType.play, state: MediaState.playing));
    player
        .reportMusicUploadProgress(selected.copyWith(queueEntryId: 'retired'));
    await Future<void>.delayed(Duration.zero);
    expect(library.savedSong(_song.videoId), isNotNull);
    expect(rows().map((r) => r.videoId), [_song.videoId, _song.videoId]);
    final written = Completer<void>();
    void changed() {
      if (!written.isCompleted &&
          library.savedSong(_otherId) != null &&
          rows().every((r) => r.videoId == _otherId)) {
        written.complete();
      }
    }

    library.changes.addListener(changed);
    try {
      player.reportMusicUploadProgress(selected);
      player.reportMusicUploadProgress(selected);
      await written.future.timeout(const Duration(seconds: 3));
    } finally {
      library.changes.removeListener(changed);
    }
    expect(rows().map((r) => r.indexId), ids);
    expect(library.savedSong(_song.videoId), isNull);
    expect(library.savedSong(_otherId)?.versionOrigin?.manual, isTrue);
    expect(library.likedSongs.single.versionOrigin?.manual, isTrue);
    expect(rows().every((r) => r.musicMetadata?.versionOrigin?.manual == true),
        isTrue);
  });

  test('ambiguous recovery switches only when the listener chooses', () async {
    final library = MusicLibraryService.forProfile(db, db.profileId);
    await library.save(MusicLibraryEntry.song(_song));
    catalog.result = MusicAlternateUploadResult(
        MusicAlternateUploadStatus.choose,
        choices: [alternate]);
    await player.playVideo([_song], fromMusic: true, audio: true);
    expect(
        player.state.mediaEvent.value, PlaybackFailureReason.chooseMusicUpload);
    expect(
        player.state.mediaCommand?.type, isNot(MediaCommandType.switchVideo));
    expect(player.alternateMusicUploadChoices.value, [alternate]);
    final occurrence = player.state.currentQueueId;

    await player.playAlternateMusicUpload(
        player.alternateMusicUploadChoices.value.single);
    expect(player.state.currentQueueId, occurrence);
    expect(player.state.mediaCommand?.type, MediaCommandType.switchVideo);
    expect(player.state.currentlyPlaying?.videoId, _song.videoId);
    expect(
        player.state.currentlyPlaying?.lengthSeconds, alternate.lengthSeconds);
    expect(api.sponsors, contains(_otherId));
    final selection =
        player.state.currentlyPlaying!.playbackSourceId as MusicAlternateUpload;
    expect(selection.userSelected, isTrue);
    expect(selection.sameRecording, isFalse);
    expect(
        player.state.currentlyPlaying!.soundingMusicVersion.videoId, _otherId);
    player.reportMusicUploadProgress(player.state.currentlyPlaying!);
    await Future<void>.delayed(Duration.zero);
    expect(library.savedSong(_song.videoId), isNotNull);
    expect(library.savedSong(_otherId), isNull);
  });

  test('a chooser cannot replace a newer selected song', () async {
    catalog.result = MusicAlternateUploadResult(
        MusicAlternateUploadStatus.choose,
        choices: [alternate]);
    await player.playVideo([_song], fromMusic: true, audio: true);
    final staleChoice = player.alternateMusicUploadChoices.value.single;
    final next = _song.copyWith(
        videoId: 'another0001', formatStreams: [], adaptiveFormats: []);
    await player.playVideo([next], fromMusic: true, audio: true);
    final currentCommand = player.state.mediaCommand;
    await player.playAlternateMusicUpload(staleChoice);
    expect(player.alternateMusicUploadChoices.value, isEmpty);
    expect(player.state.mediaCommand, same(currentCommand));
    expect(player.state.currentlyPlaying?.videoId, next.videoId);
    expect(api.sponsors, isNot(contains(_otherId)));
  });

  test('choosing another upload of a verified release keeps its recording',
      () async {
    const release = MusicMetadata(
        title: 'First light',
        artist: 'Artist',
        album: 'Dawn',
        albumPlaylistId: 'OLAK5uy_release',
        isArtTrack: true);
    final original = _song.copyWith(musicMetadata: release);
    final mirror = alternate.copyWith(musicMetadata: release);
    catalog.result = MusicAlternateUploadResult(
        MusicAlternateUploadStatus.choose,
        choices: [mirror]);
    await player.playVideo([original], fromMusic: true, audio: true);
    await player.playAlternateMusicUpload(
        player.alternateMusicUploadChoices.value.single);

    final mounted = player.state.currentlyPlaying!;
    final selection = mounted.playbackSourceId as MusicAlternateUpload;
    expect(selection.userSelected, isTrue);
    expect(selection.sameRecording, isTrue);
    expect(mounted.soundingMusicVersion.videoId, original.videoId);
  });

  test('a staged playlist choice keeps playing the old song until admitted',
      () async {
    final current = _song.copyWith(
        videoId: 'another0001', formatStreams: [], adaptiveFormats: []);
    await player.playVideo([current], fromMusic: true, audio: true);
    player.setEvent(
        const MediaEvent(state: MediaState.playing, type: MediaEventType.play));
    final preparation = HeldMusicPreparer();
    player.manualMusicPreparer = preparation;
    catalog.result = MusicAlternateUploadResult(
        MusicAlternateUploadStatus.choose,
        choices: [alternate]);
    const reference = PlaylistReference(
        kind: PlaylistSourceKind.local,
        profileId: 'default',
        playlistId: 'local:duplicate');
    final offered = Completer<void>();
    void observe() {
      if (!offered.isCompleted &&
          player.alternateMusicUploadChoices.value.isNotEmpty) {
        offered.complete();
      }
    }

    player.alternateMusicUploadChoices.addListener(observe);
    final opening = player.playPlaylist([_song, _song],
        reference: reference,
        audio: true,
        fromMusic: true,
        startIndex: 1,
        skipUnavailableOnStart: false);
    try {
      await offered.future.timeout(const Duration(seconds: 5));
      expect(player.state.currentlyPlaying?.videoId, current.videoId);
      expect(player.state.videos, [current]);
      expect(preparation.requests, isEmpty);
      await player.playAlternateMusicUpload(
          player.alternateMusicUploadChoices.value.single);
      final chosen =
          await preparation.started.future.timeout(const Duration(seconds: 5));
      expect(chosen.videoId, _song.videoId);
      expect(
          ((chosen as Video).playbackSourceId as MusicAlternateUpload)
              .upload
              .videoId,
          _otherId);
      expect(player.state.currentlyPlaying?.videoId, current.videoId);
      preparation.requests[playbackQueueId(chosen)]!.complete(true);
      await opening;
      expect(player.state.videos.map((video) => video.videoId),
          [_song.videoId, _song.videoId]);
      expect(player.state.currentQueueId,
          playbackQueueId(player.state.videos.last));
      expect(player.playlistReference, reference);
    } finally {
      player.alternateMusicUploadChoices.removeListener(observe);
    }
  });

  const second = 'alternate02';
  const third = 'alternate03';
  void stageRankedPage() {
    musicCatalogService = InvidiousMusicCatalogService(api: api);
    api.alternateRows.addAll([
      alternate,
      alternate,
      alternate.copyWith(videoId: second),
      alternate.copyWith(videoId: third),
      alternate.copyWith(videoId: 'alternate04'),
    ]);
  }

  for (final routeWide in [false, true]) {
    test(
        'silent selection keeps playing during candidate recovery: routeWide=$routeWide',
        () async {
      await seedActiveQueue();
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      final before = player.state.currentlyPlaying;
      final library = MusicLibraryService.forProfile(db, db.profileId);
      await library.save(MusicLibraryEntry.song(_song));
      stageRankedPage();
      final preparation = _CandidatePreparer();
      player.manualMusicPreparer = preparation;
      final opening = playTapped(_song);
      final first =
          await preparation.started.future.timeout(const Duration(seconds: 5));
      final queueId = playbackQueueId(first);
      expect(api.alternateDetails, [_otherId]);
      expect(player.state.currentlyPlaying, same(before));
      final failure = routeWide
          ? InvidiousServiceError('Unavailable', statusCode: 503)
          : const NoPlayableMusicRendition();
      preparation.requests[queueId]!
          .completeError(ManualMusicSourceFailure(failure));
      if (routeWide) {
        await opening;
        expect(api.alternateDetails, [_otherId]);
        expect(player.state.currentlyPlaying, same(before));
      } else {
        await preparation.secondStarted.future
            .timeout(const Duration(seconds: 5));
        expect(preparation.attempts.map(musicTimelineId), [_otherId, second]);
        expect(player.state.currentlyPlaying, same(before));
        expect(api.alternateDetails, [_otherId, second]);
        preparation.requests[queueId]!.complete(true);
        await opening;
        final played = player.state.currentlyPlaying!;
        expect(musicTimelineId(played), second);
        expect(played.videoId, _song.videoId);
        expect(library.savedSong(second), isNull);
        expect(library.savedSong(_song.videoId), isNotNull);
      }
      expect(api.alternateSearches, 1);
      expect(library.savedSong(_otherId), isNull);
    });
  }

  for (final fromQueue in [false, true]) {
    test(
        'native startup consumes at most three ranked uploads: fromQueue=$fromQueue',
        () async {
      stageRankedPage();
      if (fromQueue) {
        final first = _song.copyWith(
            videoId: 'firstItem01', formatStreams: [], adaptiveFormats: []);
        await player.playVideo([first, _song], audio: true, fromMusic: true);
        player.setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.play));
        final mounted = player.stream.firstWhere((s) =>
            s.currentlyPlaying?.playbackSourceId is MusicAlternateUpload);
        player.playNext(userInitiated: false);
        await mounted.timeout(const Duration(seconds: 5));
      } else {
        await player.playVideo([_song], audio: true, fromMusic: true);
      }
      final occurrence = player.state.currentQueueId;
      for (final candidate in [_otherId, second, third]) {
        final source = player.state.currentlyPlaying!;
        expect(musicTimelineId(source), candidate);
        expect(
            (source.playbackSourceId as MusicAlternateUpload).candidateOrdinal,
            [_otherId, second, third].indexOf(candidate) + 1);
        expect(player.state.currentQueueId, occurrence);
        expect(
            await player.recoverMusicUpload(
                source, const NoPlayableMusicRendition(),
                isCurrent: () => true),
            candidate != third);
      }
      expect(api.alternateDetails, [_otherId, second, third]);
      expect(api.alternateSearches, 1);
    });
  }

  test('decoder recovery resumes the same occurrence at its native playhead',
      () async {
    final original = _song.copyWith(
        playbackSourceId: Object(),
        playbackConnection:
            BackendPlayback(await db.getCurrentlySelectedServer()),
        formatStreams: [],
        adaptiveFormats: []);
    await player.playVideo([original], audio: true, fromMusic: true);
    final mounted = player.state.currentlyPlaying!;
    final occurrence = player.state.currentQueueId;
    expect(player.state.position, const Duration(seconds: 8));
    expect(
        await player.recoverMusicUpload(mounted, api.failure,
            isCurrent: () => true, position: const Duration(seconds: 20)),
        isTrue);
    expect(player.state.currentQueueId, occurrence);
    expect((player.state.mediaCommand!.value as SwitchVideoValue).startAt,
        const Duration(seconds: 20));
    expect(player.state.sponsorSegments.map((s) => (s.first, s.last)),
        [(10000, 14000)]);
  });

  for (final explicit in [false, true]) {
    test(
        'a different performance starts its own timeline and preserves the saved song, explicit=$explicit',
        () async {
      final original = _song.copyWith(
          isListed: true,
          playbackSourceId: Object(),
          playbackConnection:
              BackendPlayback(await db.getCurrentlySelectedServer()),
          formatStreams: [],
          adaptiveFormats: []);
      final cover = alternate.copyWith(
          isListed: true,
          title: 'First light (cover)',
          author: 'Second Artist - Topic');
      final next = original.copyWith(videoId: 'nextSong001');
      final library = MusicLibraryService.forProfile(db, db.profileId);
      await library.save(MusicLibraryEntry.song(original));
      await player.playVideo([original, next], audio: true, fromMusic: true);
      final mounted = player.state.currentlyPlaying!;
      final occurrenceId = player.state.currentQueueId!;
      if (explicit) {
        expect(
            await player.playMusicPerformance(mounted, cover,
                occurrenceId: 'stale'),
            isFalse);
        expect(
            await player.playMusicPerformance(mounted, cover,
                occurrenceId: occurrenceId),
            isTrue);
      } else {
        catalog.result = MusicAlternateUploadResult(
            MusicAlternateUploadStatus.ready,
            automatic: cover,
            sameRecording: false);
        expect(
            await player.recoverMusicUpload(mounted, api.failure,
                isCurrent: () => true, position: const Duration(seconds: 25)),
            isTrue);
      }
      final admission = player.state.currentlyPlaying!;
      final match = admission.playbackSourceId as MusicAlternateUpload;
      expect(match.sameRecording, isFalse);
      expect(match.userSelected, explicit);
      expect(musicTimelineId(admission), cover.videoId);
      expect(player.state.currentQueueId, occurrenceId);
      expect(player.state.videos.map((v) => v.videoId),
          [original.videoId, next.videoId]);
      expect((player.state.mediaCommand!.value as SwitchVideoValue).startAt,
          Duration.zero);
      player.reportMusicUploadProgress(admission);
      await Future<void>.delayed(Duration.zero);
      expect(library.savedSong(original.videoId), isNotNull);
      expect(library.savedSong(cover.videoId), isNull);
    });
  }

  test('temporary invalid audio cannot select a different performance',
      () async {
    final original = _song.copyWith(
        isListed: true,
        playbackSourceId: Object(),
        playbackConnection:
            BackendPlayback(await db.getCurrentlySelectedServer()),
        formatStreams: [],
        adaptiveFormats: []);
    await player.playVideo([original], audio: true, fromMusic: true);
    player.setEvent(
        const MediaEvent(state: MediaState.playing, type: MediaEventType.play));
    final mounted = player.state.currentlyPlaying!;
    catalog.result = MusicAlternateUploadResult(
        MusicAlternateUploadStatus.ready,
        automatic:
            alternate.copyWith(isListed: true, title: 'First light (Acoustic)'),
        sameRecording: false);
    final invalid = PlayerException(1, 'Invalid progressive media', 0,
        androidMediaFailure: AndroidMediaFailure.invalidProgressiveMedia);
    expect(
        await player.recoverMusicUpload(mounted, invalid,
            isCurrent: () => true),
        isFalse);
    expect(catalog.exactRequests, hasLength(1));
    expect(catalog.requests, isEmpty);
    expect(musicTimelineId(player.state.currentlyPlaying!), original.videoId);
  });

  test('an exhausted candidate search identifies an unavailable recording',
      () async {
    catalog.result =
        const MusicAlternateUploadResult(MusicAlternateUploadStatus.exhausted);
    await player.playVideo([_song], fromMusic: true, audio: true);
    expect(catalog.requests, hasLength(1));
    expect(player.state.mediaEvent.state, MediaState.error);
    expect(
        player.state.mediaEvent.value, PlaybackFailureReason.uploadUnavailable);
  });

  for (final automatic in [true, false]) {
    test(
        'decoder substitution retains transition intent (automatic=$automatic)',
        () async {
      final source = _song.copyWith(
        adaptiveFormats: [],
        formatStreams: [],
        playbackConnection:
            BackendPlayback(await db.getCurrentlySelectedServer()),
        playbackSourceId: Object(),
      );
      final first = source.copyWith(videoId: 'firstItem01');
      final third = source.copyWith(videoId: 'thirdItem01');
      await player
          .playVideo([first, source, third], audio: true, fromMusic: true);
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      final mounted = player.stream
          .firstWhere((s) => s.currentlyPlaying?.videoId == source.videoId)
          .timeout(const Duration(seconds: 5));
      player.playNext(userInitiated: !automatic);
      await mounted;
      final playing = player.state.currentlyPlaying!;
      expect(
          await player.recoverMusicUpload(playing, api.failure,
              isCurrent: () => true),
          isTrue);
      expect(player.state.currentlyPlaying?.playbackSourceId,
          isA<MusicAlternateUpload>());
      expect(
          player.trySkipUnavailableMusicOccurrence(
              generation: player.backendPlaybackGeneration,
              occurrenceId: player.state.currentQueueId!),
          isTrue);
      if (player.state.currentlyPlaying?.videoId != third.videoId) {
        await player.stream
            .firstWhere((s) => s.currentlyPlaying?.videoId == third.videoId)
            .timeout(const Duration(seconds: 5));
      }
    });
  }

  test('returning to a skipped occurrence can choose a fresh alternate',
      () async {
    final route = BackendPlayback(await db.getCurrentlySelectedServer());
    final first = _song.copyWith(
        videoId: 'firstItem01',
        playbackConnection: route,
        adaptiveFormats: [],
        formatStreams: []);
    final failed = _song.copyWith(queueEntryId: 'skipped-copy');
    final duplicate = _song.copyWith(
        queueEntryId: 'playing-copy',
        playbackConnection: route,
        adaptiveFormats: [],
        formatStreams: []);
    catalog.result =
        const MusicAlternateUploadResult(MusicAlternateUploadStatus.exhausted);
    await player
        .playVideo([first, failed, duplicate], audio: true, fromMusic: true);
    player.setEvent(
        const MediaEvent(state: MediaState.playing, type: MediaEventType.play));
    final skipped = player.stream
        .firstWhere((s) => s.currentQueueId == 'playing-copy')
        .timeout(const Duration(seconds: 5));
    player.setEvent(const MediaEvent(state: MediaState.completed));
    await skipped;
    expect(player.isSkippedMusicVersionTarget('skipped-copy', _song.videoId),
        isTrue);
    expect(player.isSkippedMusicVersionTarget('playing-copy', _song.videoId),
        isFalse);
    catalog.requests.clear();
    catalog.result = MusicAlternateUploadResult(
        MusicAlternateUploadStatus.choose,
        choices: [alternate]);

    Future<MusicAlternateUploadStatus> find(
            Future<Video?> Function(List<Video>) choose) =>
        player.findSkippedMusicVersion('skipped-copy', _song.videoId,
            choose: choose, isCurrent: () => true);
    expect(await find((_) async => null), MusicAlternateUploadStatus.cancelled);
    expect(player.state.currentQueueId, 'playing-copy');
    expect(
        await find((choices) async {
          expect(choices, [alternate]);
          expect(player.state.currentQueueId, 'playing-copy');
          return choices.single;
        }),
        MusicAlternateUploadStatus.ready);
    expect(catalog.requests.map((v) => v.queueEntryId),
        ['skipped-copy', 'skipped-copy']);
    expect(player.state.currentQueueId, 'skipped-copy');
    expect(player.state.playQueue, ['playing-copy']);
    final transport =
        player.state.currentlyPlaying!.playbackSourceId as MusicAlternateUpload;
    expect(transport.upload.videoId, _otherId);
    expect(transport.confident, isFalse);
    expect(transport.userSelected, isTrue);
    expect(transport.sameRecording, isFalse);
  });

  for (final status in [
    MusicAlternateUploadStatus.ready,
    MusicAlternateUploadStatus.exhausted,
    MusicAlternateUploadStatus.rateLimited,
    MusicAlternateUploadStatus.instanceUnavailable,
    MusicAlternateUploadStatus.choose,
  ]) {
    test('autoplay waits for alternate recovery before advancing ($status)',
        () async {
      final route = BackendPlayback(await db.getCurrentlySelectedServer());
      final readySong = _song.copyWith(
          videoId: 'firstItem01',
          playbackConnection: route,
          adaptiveFormats: [],
          formatStreams: []);
      final successor = readySong.copyWith(videoId: 'thirdItem01');
      catalog.result = MusicAlternateUploadResult(status,
          automatic:
              status == MusicAlternateUploadStatus.ready ? alternate : null,
          choices:
              status == MusicAlternateUploadStatus.choose ? [alternate] : []);
      await player.playVideo([readySong, _song, successor],
          audio: true, fromMusic: true);
      player.setEvent(const MediaEvent(
          state: MediaState.playing, type: MediaEventType.play));
      final skipped = status == MusicAlternateUploadStatus.exhausted ||
          status == MusicAlternateUploadStatus.choose;
      final settled = player.stream.firstWhere((s) {
        if (status == MusicAlternateUploadStatus.ready) {
          return s.currentlyPlaying?.playbackSourceId is MusicAlternateUpload;
        }
        if (skipped) {
          return s.currentlyPlaying?.videoId == successor.videoId;
        }
        return s.currentQueueId == _song.videoId &&
            s.mediaEvent.state == MediaState.error;
      }).timeout(const Duration(seconds: 5));
      player.setEvent(const MediaEvent(state: MediaState.completed));
      await settled;
      expect(catalog.requests.map((v) => v.videoId), [_song.videoId]);
      expect(player.isMusicQueueOccurrenceUnavailable(_song.videoId), skipped);
      expect(player.state.currentQueueId,
          skipped ? successor.videoId : _song.videoId);
      if (status == MusicAlternateUploadStatus.exhausted) {
        // On the next repeat-all cycle the failed occurrence is kept in the
        // queue for Retry. It must not take a slot from the rolling window.
        final oldPlatform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        void observe(List<IdedVideo> _) {}
        try {
          await settings.setRepeatMode(PlayerRepeat.repeatAll);
          player.awaitMusicStandby = (_) async => false;
          player.addAdjacentMusicListener(observe);
          player.setMusicOpeningPlaybackReady(true);
          // This test drives the player without a decoder. Confirm progress on
          // the successor before expecting the next repeat cycle to prefetch.
          player.confirmMusicStartup(player.state.currentlyPlaying!,
              generation: player.backendPlaybackGeneration);
          final statuses = player.musicQueuePreparationStatuses;
          final scheduled = Completer<void>();
          void changed() {
            if (!scheduled.isCompleted &&
                statuses.value.containsKey(readySong.videoId)) {
              scheduled.complete();
            }
          }

          statuses.addListener(changed);
          try {
            changed();
            await scheduled.future.timeout(const Duration(seconds: 5));
            expect(statuses.value.keys, [readySong.videoId]);
          } finally {
            statuses.removeListener(changed);
          }
        } finally {
          player.setMusicOpeningPlaybackReady(false);
          player.removeAdjacentMusicListener(observe);
          player.awaitMusicStandby = null;
          debugDefaultTargetPlatformOverride = oldPlatform;
        }
      }

      if (status == MusicAlternateUploadStatus.choose) {
        expect(player.alternateMusicUploadChoices.value, isEmpty);
      }
    });
  }

  test('a retry directive on an item failure does not substitute or skip it',
      () async {
    api.failure = InvidiousServiceError('Video unavailable',
        statusCode: 404,
        errorCode: 'Video unavailable',
        retryAfter: Duration.zero);
    await player.playVideo([_song], fromMusic: true, audio: true);
    expect(catalog.requests, isEmpty);
    expect(player.state.mediaEvent.state, MediaState.error);
    expect(player.state.mediaEvent.value, PlaybackFailureReason.rateLimited);
  });

  for (final status in [429, 503]) {
    test('HTTP $status finishes without trying another upload', () async {
      api.failure = InvidiousServiceError('Service unavailable',
          statusCode: status, retryAfter: const Duration(seconds: 20));
      await player.playVideo([_song], fromMusic: true, audio: true);
      expect(catalog.requests, isEmpty);
      expect(player.alternateMusicUploadChoices.value, isEmpty);
      expect(player.state.mediaEvent.state, MediaState.error);
      // A Retry-After on the response applies to this instance, even on 503.
      expect(player.state.mediaEvent.value, PlaybackFailureReason.rateLimited);
    });
  }
}
