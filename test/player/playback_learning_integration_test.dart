import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:audio_session/audio_session.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/music/models/local_music_track.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/services/music_listening_history.dart';
import 'package:clipious/music/services/local_music_library.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/local_music_playback.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/recommendations/music_playlist_recommendation_exclusions.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/recommendations/recommendation_snapshot.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:easy_debounce/easy_throttle.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_settings_cubit.dart';

class _RecoveryCatalog extends MusicCatalogService {
  final MusicAlternateUploadResult result;

  _RecoveryCatalog(this.result);

  @override
  Future<MusicAlternateUploadResult> prepareAlternateUpload(Video original,
          {required bool Function() isCurrent, Server? expectedServer}) async =>
      result;
}

enum _LearningGate {
  ignoredCover,
  ignoredRequest,
  excludedPlaylist,
  blockedCoverArtist,
  disabledLearning
}

class _LearningPlayer extends PlayerCubit {
  _LearningPlayer(SettingsCubit settings, int Function() clock)
      : super(PlayerState.init(null), settings,
            learningTimeMicroseconds: clock);

  @override
  Future<void> onReady() async {}

  @override
  void mapMediaEventToMediaHandler(MediaEvent event) {}

  void seed(Video video) => emit(state.copyWith(
      videos: [video],
      currentlyPlaying: video,
      isPlaying: true,
      isHidden: false));

  void seedDevice(LocalMusicTrack track) {
    final item = localMusicPlaybackEntry(track, db.profileId);
    emit(state.copyWith(
        videos: [],
        currentlyPlaying: null,
        offlineVideos: [item],
        offlineCurrentlyPlaying: item,
        isAudio: true,
        isPlaying: true,
        isHidden: false));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('videre/recommendations');
  const video = Video(
      videoId: 'abcdefghijk', title: 'Actual playback', lengthSeconds: 100);
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late _LearningPlayer player;
  late List<Map<Object?, Object?>> events;
  var time = 0;

  void sample(int seconds, {int? position}) {
    time = seconds * 1000000;
    player.setEvent(MediaEvent(
        type: MediaEventType.playbackSample,
        state: MediaState.playing,
        value: Duration(seconds: position ?? seconds)));
  }

  setUp(() async {
    EasyThrottle.cancel(skipToVideoThrottleName);
    db = await SembastSqfDb.createInMemory();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    player = _LearningPlayer(settings, () => time)..seed(video);
    events = [];
    time = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      events.addAll((args['events'] as List).cast<Map<Object?, Object?>>());
      return {
        'state': {'schemaVersion': 1, 'domain': args['domain']},
        'ranked': <Object?>[],
        'summary': <String, Object?>{},
      };
    });
  });

  tearDown(() async {
    EasyThrottle.cancel(skipToVideoThrottleName);
    if (!player.isClosed) await player.close();
    await RecommendationService.flushPending();
    RecommendationService.forgetProfile(db, db.profileId);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await settings.close();
    await app.close();
    await db.close();
  });

  test('animated UI progress never becomes consumption evidence', () async {
    for (final seconds in [0, 50, 90]) {
      time = seconds * 1000000;
      player.setEvent(MediaEvent(
          type: MediaEventType.progress,
          state: MediaState.playing,
          value: Duration(seconds: seconds)));
    }
    await player.close();
    expect(events, isEmpty);
  });

  group('Music performance learning', () {
    const domain = RecommendationDomain.music;
    late Video original;
    late Video cover;

    setUp(() async {
      const server = Server(url: 'https://instance.example');
      await db.upsertServer(server);
      await db.useServer(server);
      for (final type in SponsorSegmentType.values) {
        await db.saveSetting(SettingsValue(type.settingsName(), 'false'));
      }
      player.audioSession = await AudioSession.instance;
      final previousCatalog = musicCatalogService;
      addTearDown(() => musicCatalogService = previousCatalog);
      original = video.copyWith(
          videoId: 'original_01',
          title: 'Night Train',
          author: 'Original artist',
          authorId: 'UC0123456789012345678901',
          isListed: true,
          musicMetadata: const MusicMetadata(
              title: 'Night Train', artist: 'Original artist'),
          playbackConnection:
              BackendPlayback(await db.getCurrentlySelectedServer()),
          playbackSourceId: Object(),
          adaptiveFormats: [],
          formatStreams: []);
      cover = original.copyWith(
          videoId: 'coverartist',
          title: 'Night Train (live cover)',
          author: 'Cover artist',
          authorId: 'UC1123456789012345678901',
          genre: 'Music',
          musicMetadata: null,
          lengthSeconds: 130,
          playbackSourceId: Object());
    });

    Future<void> recover(Video upload, {required bool sameRecording}) async {
      musicCatalogService = _RecoveryCatalog(MusicAlternateUploadResult(
          MusicAlternateUploadStatus.ready,
          automatic: upload,
          sameRecording: sameRecording));
      expect(
          await player.recoverMusicUpload(
              player.state.currentlyPlaying!, const NoPlayableMusicRendition(),
              isCurrent: () => true),
          isTrue);
    }

    Future<RecommendationSnapshot> snapshot() async {
      await RecommendationService.flushPending();
      return RecommendationSnapshot.tryParse(
          db.getSettings(recommendationSettingName(domain))?.value,
          domain: domain)!;
    }

    for (final manual in [false, true]) {
      test(
          'a ${manual ? 'manually chosen' : 'recovered'} cover earns only its confirmed time',
          () async {
        await player.playMusicResultSong(original);
        final occurrence = player.state.currentQueueId!;
        sample(0);
        sample(18);
        final first = (await snapshot()).pendingPlayback.single;
        expect(first.candidate['id'], original.videoId);
        expect(first.source, MusicPlaybackSource.selected);

        if (manual) {
          expect(
              await player.playMusicPerformance(
                  player.state.currentlyPlaying!, cover,
                  occurrenceId: occurrence),
              isTrue);
        } else {
          await recover(cover, sameRecording: false);
        }
        expect(player.state.currentQueueId, occurrence);
        expect(player.state.currentlyPlaying?.videoId, original.videoId);
        final source = manual
            ? MusicPlaybackSource.selected
            : MusicPlaybackSource.autoplay;
        sample(23, position: 0);
        sample(40, position: 17);
        final second = (await snapshot()).pendingPlayback.single;
        expect(second.id, isNot(first.id));
        expect(second.recording?.id, cover.videoId);
        expect(second.candidate['artistKey'], 'uploader:${cover.authorId}');
        expect(second.playedMs, 17000);
        expect(second.durationMs, 130000);
        expect(second.source, source);

        await player.close();
        expect(events.map((event) => event['id']), [first.id, second.id]);
        expect(events.map((event) => event['type']), ['listen', 'listen']);
        expect(
            events.map((event) => event['source']), ['selected', source.name]);
        expect(events.map((event) => event['playedMs']), [18000, 17000]);
        expect(events.map((event) => event['skipped']), [false, false]);
        expect(events.map((event) => (event['candidate'] as Map)['artist']),
            [original.author, cover.author]);
        expect((await snapshot()).pendingPlayback, isEmpty);
      });
    }

    for (final linked in [true, false]) {
      test(
          'selecting a ${linked ? 'linked' : 'distributor-credited'} cover keeps its performer in the checkpoint and replay',
          () async {
        const artist = 'Cover Singer';
        const performerId = 'UCbbbbbbbbbbbbbbbbbbbbbb';
        final performance = cover.copyWith(
          title: 'Night Train',
          author: linked ? 'Compilation Label' : 'Various Artists - Topic',
          description: linked
              ? null
              : 'Provided to YouTube by Distributor\n\n'
                  'Night Train · $artist\n\n'
                  'Cover Album\n\n℗ Label\n\nAuto-generated by YouTube.',
          musicMetadata: linked
              ? const MusicMetadata(
                  title: 'Night Train',
                  artist: artist,
                  artistCredits: [
                      MusicArtistCredit(name: artist, id: performerId)
                    ])
              : null,
        );
        await player.playMusicResultSong(original);
        expect(
            await player.playMusicPerformance(
                player.state.currentlyPlaying!, performance,
                occurrenceId: player.state.currentQueueId!),
            isTrue);
        sample(0);
        sample(20);

        final candidate = (await snapshot()).pendingPlayback.single.candidate;
        final key = linked ? 'artist:$performerId' : 'name:cover singer';
        expect(candidate['id'], performance.videoId);
        expect(candidate['authorId'], performance.authorId);
        expect(candidate['author'], performance.author);
        expect(candidate['artist'], artist);
        expect(candidate['artistKey'], key);
        expect(candidate['creditedArtist'], isTrue);

        await player.close();
        final replay = (await snapshot()).musicReplay!.steps.single.event;
        expect(replay['candidate'], events.single['candidate']);
        expect(replay['source'], 'selected');
        expect((replay['candidate'] as Map)['artistKey'], key);
        expect((replay['candidate'] as Map)['creditedArtist'], isTrue);
      });
    }

    test(
        'an exact recording on another upload retains one selection and checkpoint',
        () async {
      await player.playMusicResultSong(original);
      sample(0);
      sample(18);
      final first = (await snapshot()).pendingPlayback.single;
      final mirror = original.copyWith(
          videoId: 'mirrorvideo',
          author: 'Archive uploader',
          authorId: 'UC2123456789012345678901',
          musicMetadata: null,
          playbackSourceId: Object());
      await recover(mirror, sameRecording: true);
      sample(24, position: 18);
      sample(41, position: 35);
      final next = (await snapshot()).pendingPlayback.single;
      expect(next.id, first.id);
      expect(next.recording?.id, original.videoId);
      expect(next.candidate['artistKey'], 'uploader:${original.authorId}');
      expect(next.source, MusicPlaybackSource.selected);
      expect(next.playedMs, 35000);
      await player.close();
      expect(events.single['id'], first.id);
      expect(events.single['playedMs'], 35000);
    });

    test(
        'choosing a second upload of the same distributor release keeps the cover listen',
        () async {
      const album = 'OLAK5uy_CoverRelease';
      final track = cover.copyWith(
          musicMetadata: const MusicMetadata(
              title: 'Night Train (live cover)',
              artist: 'Cover artist',
              albumPlaylistId: album,
              isArtTrack: true));
      final mirror = cover.copyWith(
          videoId: 'coversister',
          authorId: 'UC2123456789012345678901',
          lengthSeconds: 131,
          playbackSourceId: Object(),
          musicMetadata: const MusicMetadata(
              title: 'Night Train (Live Cover)',
              artist: 'Cover artist',
              albumPlaylistId: album,
              isArtTrack: true));

      await player.playMusicResultSong(original);
      final occurrence = player.state.currentQueueId!;
      await recover(track, sameRecording: false);
      sample(0);
      sample(18);
      final first = (await snapshot()).pendingPlayback.single;
      expect(first.candidate['id'], track.videoId);
      expect(first.recording?.releaseTrack, isNotNull);

      expect(
          await player.playMusicPerformance(
              player.state.currentlyPlaying!, mirror,
              occurrenceId: occurrence),
          isTrue);
      expect(musicTimelineId(player.state.currentlyPlaying!), mirror.videoId);
      expect(player.state.currentQueueId, occurrence);
      sample(24, position: 0);
      sample(44, position: 20);
      final next = (await snapshot()).pendingPlayback.single;
      expect(next.id, first.id);
      expect(next.source, MusicPlaybackSource.autoplay);
      expect(next.playedMs, 38000);
      expect(next.candidate['id'], track.videoId);
      expect(next.candidate['artistKey'], 'uploader:${track.authorId}');

      await player.close();
      expect(events.single['id'], first.id);
      expect(events.single['source'], 'autoplay');
      expect(events.single['playedMs'], 38000);
    });

    test(
        'admitting a cover and receiving only its initial position earns no listen',
        () async {
      await player.playMusicResultSong(original);
      sample(0);
      await recover(cover, sameRecording: false);
      sample(20, position: 0);
      sample(40, position: 0);
      await player.close();
      expect(events, isEmpty);
      expect((await snapshot()).pendingPlayback, isEmpty);
    });

    test(
        'ignoring the requested song retires its cover checkpoint without ignoring the cover itself',
        () async {
      final recommendations =
          RecommendationService.forProfile(db, db.profileId);
      await player.playMusicResultSong(original);
      await recover(cover, sameRecording: false);
      sample(0);
      sample(18);
      final pending = (await snapshot()).pendingPlayback.single;
      expect(pending.recording?.id, cover.videoId);

      expect(await recommendations.ignoreMusicSong(original), isNotNull);
      expect((await snapshot()).pendingPlayback, isEmpty);
      sample(36);
      expect((await snapshot()).pendingPlayback, isEmpty);
      expect(recommendations.isMusicSongIgnored(cover), isFalse);

      final direct = cover.copyWith(
          musicMetadata: const MusicMetadata(
              title: 'Night Train (live cover)', artist: 'Cover artist'));
      await player.playMusicResultSong(direct);
      sample(37, position: 0);
      sample(57, position: 20);
      await player.close();
      expect(events, hasLength(1));
      expect(events.single['type'], 'listen');
      expect(events.single['source'], 'selected');
      expect(events.single['playedMs'], 20000);
      expect((events.single['candidate'] as Map)['id'], cover.videoId);
      expect(events.single['id'], isNot(pending.id));
    });

    for (final gate in _LearningGate.values) {
      test('${gate.name} prevents fallback checkpoints and listens', () async {
        final recommendations =
            RecommendationService.forProfile(db, db.profileId);
        PlaylistReference? playlist;
        switch (gate) {
          case _LearningGate.ignoredCover:
            await recommendations.ignoreMusicSong(cover);
          case _LearningGate.ignoredRequest:
            await recommendations.ignoreMusicSong(original);
          case _LearningGate.excludedPlaylist:
            playlist = PlaylistReference(
                kind: PlaylistSourceKind.local,
                playlistId: 'local:excluded',
                profileId: db.profileId);
            await MusicPlaylistRecommendationExclusions.forDatabase(db)
                .setExcluded(playlist, excluded: true, isCurrent: () => true);
          case _LearningGate.blockedCoverArtist:
            await recommendations.feedback(
                cover, domain, RecommendationFeedback.block);
          case _LearningGate.disabledLearning:
            await recommendations.setLearningEnabled(domain, false);
        }
        await player.playVideo([original],
            audio: true, fromMusic: true, recommendationSource: playlist);
        await recover(cover, sameRecording: false);
        sample(0);
        sample(20);
        expect((await snapshot()).pendingPlayback, isEmpty);
        await player.close();
        expect(events.where((event) => event['type'] == 'listen'), isEmpty);
      });
    }
  });

  test('native samples count time once and exclude seek jumps', () async {
    sample(0);
    sample(10);
    player.seek(const Duration(seconds: 80));
    sample(11, position: 80);
    sample(13, position: 82);
    await player.close();
    expect(events, hasLength(1));
    expect(events.single['playedMs'], 12000);
    expect(events.single['skipped'], isFalse);
  });

  test('device audio never contributes native samples to recommendations',
      () async {
    player.seedDevice(const LocalMusicTrack(
        uri: 'content://media/tree/music/document/local',
        title: 'Local recording',
        durationMs: 60000));
    sample(0);
    sample(15);
    sample(30);
    await player.close();
    await RecommendationService.flushPending();
    expect(events, isEmpty);
    expect(
        db.getSettings(recommendationSettingName(RecommendationDomain.music)),
        isNull);
  });

  test('authorized embedded tags contribute only canonical genre evidence',
      () async {
    const files = MethodChannel('com.github.dvbeckwitt.videre/local_music');
    const tree =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic';
    const uri = '$tree/document/primary%3AMusic%2FPrivate%20name.mp3';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        files,
        (call) async => switch (call.method) {
              'getFolder' || 'pickFolder' => {'uri': tree, 'name': 'Music'},
              'checkFolderAccess' => true,
              'listTracks' => [
                  {
                    'uri': uri,
                    'title': 'Private recording title',
                    'artist': 'Private recording artist',
                    'durationMs': 60000,
                    'genre': 'Electronic',
                  },
                ],
              'listMovedFileRepairs' => <String, Object?>{},
              'forgetFolder' => null,
              _ => throw UnsupportedError(call.method),
            });
    final library = LocalMusicLibrary.instance;
    addTearDown(() async {
      await library.disable();
      messenger.setMockMethodCallHandler(files, null);
    });
    await library.initialize();
    await library.chooseFolder();
    if (!library.loaded) await library.refresh();
    final authorized = library.tracks.single;
    player.seedDevice(authorized);
    sample(0);
    sample(29);
    await RecommendationService.flushPending();
    expect(events, isEmpty);
    sample(31);
    await player.close();
    final event = events.single;
    expect(event, containsPair('type', 'genreListen'));
    expect(event, containsPair('genre', 'electronic'));
    expect(event, containsPair('playedMs', 31000));
    expect(event, containsPair('durationMs', 60000));
    expect(event, isNot(contains('candidate')));
    expect(event.toString(), isNot(contains('Private')));
    expect(event.toString(), isNot(contains(authorized.playbackId)));
    expect(event.toString(), isNot(contains(uri)));
  });

  test('only early unseeked skips of selected songs count as skip evidence',
      () async {
    const server = Server(url: 'https://instance.example');
    await db.upsertServer(server);
    await db.useServer(server);
    for (final type in SponsorSegmentType.values) {
      await db.saveSetting(SettingsValue(type.settingsName(), 'false'));
    }
    player.audioSession = await AudioSession.instance;
    final songs = [
      for (final id in [
        'abcdefghijk',
        'bbbbbbbbbbb',
        'ccccccccccc',
        'ddddddddddd',
        'eeeeeeeeeee'
      ])
        video.copyWith(
            videoId: id,
            lengthSeconds: 200,
            musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
            formatStreams: [],
            adaptiveFormats: []),
    ];
    await player.playVideo(songs,
        fromMusic: true, songTap: true, startIndex: 0);
    final order = player.state.videos.map(playbackQueueId).toList();
    expect(player.state.currentQueueId, order.first);
    sample(0);
    sample(5);
    await player.selectQueueOccurrence(order[1]);
    expect(player.state.currentQueueId, order[1]);
    sample(6, position: 0);
    sample(11, position: 5);
    player.seek(const Duration(seconds: 40));
    await player.selectQueueOccurrence(order[2]);
    expect(player.state.currentQueueId, order[2]);
    sample(12, position: 0);
    sample(17, position: 5);
    final advanced =
        player.stream.firstWhere((state) => state.currentQueueId == order[3]);
    player.playNext(userInitiated: false);
    await advanced.timeout(const Duration(seconds: 5));
    sample(18, position: 0);
    sample(34, position: 16);
    await RecommendationService.flushPending();
    const domain = RecommendationDomain.music;
    final snapshot = RecommendationSnapshot.tryParse(
        db.getSettings(recommendationSettingName(domain))?.value,
        domain: domain)!;
    expect(
        snapshot.pendingPlayback.single.source, MusicPlaybackSource.autoplay);
    await player.selectQueueOccurrence(order.last);
    expect(player.state.currentQueueId, order.last);
    sample(35, position: 0);
    sample(40, position: 5);
    await player.close();
    expect(events.map((event) => (event['type'], event['source'])), [
      ('skip', 'selected'),
      ('listen', 'selected'),
      ('listen', 'selected'),
      ('listen', 'autoplay'),
      ('listen', 'selected'),
    ]);
    expect(events.first, containsPair('intentional', true));
  });

  test('excluded playlist playback keeps history but never checkpoints',
      () async {
    const server = Server(url: 'https://instance.example');
    await db.upsertServer(server);
    await db.useServer(server);
    for (final type in SponsorSegmentType.values) {
      await db.saveSetting(SettingsValue(type.settingsName(), 'false'));
    }
    player.audioSession = await AudioSession.instance;
    final source = PlaylistReference(
        kind: PlaylistSourceKind.local,
        playlistId: 'local:quiet',
        profileId: db.profileId);
    final exclusions = MusicPlaylistRecommendationExclusions.forDatabase(db);
    await exclusions.setExcluded(source, excluded: true, isCurrent: () => true);
    final song = video.copyWith(
        musicMetadata:
            const MusicMetadata(title: 'Shared song', artist: 'Creator'),
        formatStreams: [],
        adaptiveFormats: []);
    final setting = recommendationSettingName(RecommendationDomain.music);
    final history = MusicListeningHistory.forProfile(db, db.profileId);

    await player.playPlaylist([song], reference: source, fromMusic: true);
    expect(player.state.currentlyPlaying?.videoId, song.videoId);
    final recorded = Completer<void>();
    void onHistoryChanged() {
      if (!recorded.isCompleted &&
          history.events(trackId: song.videoId).isNotEmpty) {
        recorded.complete();
      }
    }

    history.changes.addListener(onHistoryChanged);
    try {
      player.setEvent(const MediaEvent(
          type: MediaEventType.play, state: MediaState.playing));
      await recorded.future.timeout(const Duration(seconds: 5));
    } finally {
      history.changes.removeListener(onHistoryChanged);
    }
    expect(db.getPlaybackHistory(PlaybackHistoryOrigin.music).single.videoId,
        song.videoId);
    sample(0);
    sample(18);
    await RecommendationService.flushPending();
    expect(db.getSettings(setting), isNull);

    await exclusions.setExcluded(source,
        excluded: false, isCurrent: () => true);
    sample(35);
    await RecommendationService.flushPending();
    expect(db.getSettings(setting), isNull);
    await history.setRecordingPaused(true);
    await player.playPlaylist([song], reference: source, fromMusic: true);
    player.setEvent(
        const MediaEvent(type: MediaEventType.play, state: MediaState.playing));
    sample(36, position: 0);
    sample(53, position: 17);
    await player.close();
    expect(events, hasLength(1));
    expect(events.single['playedMs'], 17000);
    expect(history.events(trackId: song.videoId), hasLength(1));
  });

  test('a queued playlist occurrence is excluded independently of its copy',
      () async {
    const server = Server(url: 'https://instance.example');
    await db.upsertServer(server);
    await db.useServer(server);
    for (final type in SponsorSegmentType.values) {
      await db.saveSetting(SettingsValue(type.settingsName(), 'false'));
    }
    player.audioSession = await AudioSession.instance;
    final source = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: 'PLquiet',
        profileId: db.profileId);
    await MusicPlaylistRecommendationExclusions.forDatabase(db)
        .setExcluded(source, excluded: true, isCurrent: () => true);
    final song = video.copyWith(
        musicMetadata:
            const MusicMetadata(title: 'Shared song', artist: 'Creator'),
        formatStreams: [],
        adaptiveFormats: []);

    await player.playVideo([song], fromMusic: true);
    expect(
        await player.enqueueMusicSongs([song],
            next: false, recommendationSource: source),
        isTrue);
    final queueIds = player.state.videos.map(playbackQueueId).toList();
    expect(queueIds, hasLength(2));
    expect(queueIds.toSet(), hasLength(2));
    sample(0);
    sample(20);
    await player.selectQueueOccurrence(queueIds.last);
    expect(player.state.currentQueueId, queueIds.last);
    sample(21, position: 0);
    sample(45, position: 24);
    await player.close();
    expect(events, hasLength(1));
    expect(events.single['playedMs'], 20000);
    expect(player.savedSession?.musicRecommendationSources, {
      queueIds.last: musicPlaylistRecommendationKey(source),
    });
  });

  test('background and pause checkpoints preserve one seek-immune occurrence',
      () async {
    final key = recommendationSettingName(RecommendationDomain.video);
    Future<RecommendationSnapshot> saved() async {
      await RecommendationService.flushPending();
      return RecommendationSnapshot.tryParse(db.getSettings(key)?.value)!;
    }

    sample(0);
    sample(16);
    final periodic = (await saved()).pendingPlayback.single;
    expect(periodic.playedMs, 16000);
    // Same command path as a SponsorBlock jump. The new position is not time.
    player.seek(const Duration(seconds: 75));
    sample(17, position: 75);
    sample(20, position: 78);
    player.didChangeAppLifecycleState(AppLifecycleState.paused);
    final background = (await saved()).pendingPlayback.single;
    expect(background.id, periodic.id);
    expect(background.playedMs, 19000);
    expect(player.requestedPlaying, isTrue);
    sample(23, position: 81);
    player.pause();
    final paused = (await saved()).pendingPlayback.single;
    expect(paused.id, periodic.id);
    expect(paused.playedMs, 22000);
    expect(events, isEmpty);

    await player.close();
    expect(events.single['id'], periodic.id);
    expect(events.single['playedMs'], 22000);
    expect((await saved()).pendingPlayback, isEmpty);
  });

  test('Next without a successor does not split a listening session', () async {
    sample(0);
    sample(10);
    player.playNext();
    await Future<void>.delayed(Duration.zero);
    sample(20);
    await player.close();
    expect(events, hasLength(1));
    expect(events.single['playedMs'], 20000);
    expect(events.single['skipped'], isFalse);
  });

  for (final previous in [true, false]) {
    test(
        '${previous ? 'Previous at the start' : 'repeat-one Next'} is a rewind',
        () async {
      if (!previous) await settings.setRepeatMode(PlayerRepeat.repeatOne);
      sample(0);
      sample(15);
      if (previous) {
        player.playPrevious();
      } else {
        player.playNext();
      }
      await Future<void>.delayed(Duration.zero);
      sample(16, position: 0);
      sample(21, position: 5);
      await player.close();
      expect(events, hasLength(1));
      expect(events.single['playedMs'], 20000);
      expect(events.single['skipped'], isFalse);
    });
  }

  test('a completed repeat-one occurrence starts a new Music listen', () async {
    player.seed(video.copyWith(
        musicMetadata:
            const MusicMetadata(title: 'Repeated track', artist: 'Creator')));
    await settings.setRepeatMode(PlayerRepeat.repeatOne);
    sample(0);
    sample(60);
    player.setEvent(const MediaEvent(state: MediaState.completed));
    await Future<void>.delayed(Duration.zero);
    sample(61, position: 0);
    sample(121, position: 60);
    await player.close();
    expect(events, hasLength(2));
    expect(events.map((event) => event['playedMs']), [60000, 60000]);
    expect(events.map((event) => event['id']).toSet(), hasLength(2));
    expect(events.map((event) => event['completed']), [true, false]);
    expect(events.every((event) => event['skipped'] == false), isTrue);
  });

  test('only an explicit advancing watch records a selection, not autoplay',
      () async {
    const server = Server(url: 'https://instance.example');
    await db.upsertServer(server);
    await db.useServer(server);
    for (final type in SponsorSegmentType.values) {
      await db.saveSetting(SettingsValue(type.settingsName(), 'false'));
    }
    player.audioSession = await AudioSession.instance;
    final first = video.copyWith(formatStreams: [], adaptiveFormats: []);
    final second = first.copyWith(videoId: 'abcdefghijl');
    player.noteWatchSelection(first.videoId);
    await player.playVideo([first, second], playing: true);
    // Setup and a single initial observation are not a confirmed view.
    sample(0);
    await RecommendationService.flushPending();
    expect(events, isEmpty);
    sample(3);
    await RecommendationService.flushPending();
    expect(events.single['type'], 'click');

    final advanced = player.stream.firstWhere(
        (state) => state.currentlyPlaying?.videoId == second.videoId);
    player.setEvent(const MediaEvent(state: MediaState.completed));
    await advanced.timeout(const Duration(seconds: 2));
    player.setEvent(
        const MediaEvent(type: MediaEventType.play, state: MediaState.playing));
    sample(4, position: 0);
    sample(8, position: 4);
    await player.close();
    expect(events.where((event) => event['type'] == 'click'), hasLength(1));
    expect(events.where((event) => event['type'] == 'listen'), hasLength(2));
  });

  test('reset during playback discards all pre-reset consumption', () async {
    sample(0);
    sample(40);
    await RecommendationService.forProfile(db, db.profileId)
        .reset(RecommendationDomain.video);
    sample(45);
    sample(50);
    await player.close();
    expect(events, hasLength(1));
    expect(events.single['playedMs'], 5000);
  });

  test('natural completion records one completed session, never a skip',
      () async {
    await settings.setAutoplayQueue(false);
    sample(0);
    sample(90);
    player.setEvent(const MediaEvent(state: MediaState.completed));
    await player.close();
    expect(events, hasLength(1));
    expect(events.single['completed'], isTrue);
    expect(events.single['skipped'], isFalse);
  });
}
