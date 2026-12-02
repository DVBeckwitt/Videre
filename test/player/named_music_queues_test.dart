import 'dart:async';
import 'dart:convert';

import 'package:audio_session/audio_session.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/media_handler.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/named_music_queue.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/models/playback_session.dart';
import 'package:clipious/player/models/playback_session_persistence.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/recommendations/music_playlist_recommendation_exclusions.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

const _music = MusicMetadata(title: 'Song', artist: 'Artist');

Video _song(String id) => Video(
      videoId: id,
      lengthSeconds: 120,
      musicMetadata: _music,
      formatStreams: const [],
      adaptiveFormats: const [],
    );

class _MusicService extends Service {
  Future<Video> Function()? heldSong;

  @override
  Future<Video> getVideo(String videoId,
          {Server? serverOverride,
          void Function(BackendPlayback request)? onBackendRequest,
          VideoLoadObserver? loadObserver}) async =>
      Video(
          videoId: videoId,
          lengthSeconds: 180,
          formatStreams: const [],
          adaptiveFormats: const []);

  @override
  Future<bool> isLoggedIn() async => false;

  @override
  Future<List<SponsorSegment>> getSponsorSegments(
          String videoId, List<SponsorSegmentType> categories) async =>
      [];

  @override
  Future<Video> getMusicVideo(String videoId,
      {Server? serverOverride,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) async {
    if (videoId == 'held' && heldSong != null) return heldSong!();
    return _song(videoId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SembastSqfDb database;
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late List<TestPlayerCubit> players;

  Future<TestPlayerCubit> createPlayer({bool fromMusic = false}) async {
    final player =
        TestPlayerCubit(PlayerState.init(null), settings, fromMusic: fromMusic);
    players.add(player);
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(player);
    return player;
  }

  setUp(() async {
    db = database = await SembastSqfDb.createInMemory();
    service = _MusicService();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    players = [];
  });

  tearDown(() async {
    for (final player in players) {
      if (!player.isClosed) await player.close();
    }
    await settings.close();
    await app.close();
    await database.close();
  });

  const watch = Video(
      videoId: 'watch',
      title: 'Watch video',
      lengthSeconds: 180,
      formatStreams: [],
      adaptiveFormats: []);

  test('Watch leaves the exact Music queue dormant through restart', () async {
    var player = await createPlayer();
    const playlist = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: 'PLpaused',
        profileId: 'default',
        displayTitle: 'Paused playlist');
    await player.playPlaylist(
        [_song('repeat'), _song('repeat'), _song('upcoming'), _song('next')],
        reference: playlist, startIndex: 1, fromMusic: true);
    final ids = player.state.videos.map(playbackQueueId).toList();
    player.moveQueueOccurrence(ids[3], beforeId: ids[2]);
    const position = Duration(milliseconds: 23875);
    player.seek(position);
    expect(player.addMusicRequest(_song('requested')), isTrue);
    await player.playVideo([watch], audio: false, playing: true);
    expect(player.state.currentQueueId, 'watch');
    expect(player.state.isAudio, isFalse);
    expect(player.requestedPlaying, isTrue);
    final watchCommand = player.state.mediaCommand;
    final preview = player.suspendedMusicSession!;
    expect(preview.currentId, ids[1]);
    expect(preview.position, position);
    expect(preview.played, [ids[0]]);
    expect(preview.next, [ids[3], ids[2]]);
    expect(preview.playlistReference, playlist);
    expect(playbackQueueId(player.suspendedMusicEntry!), ids[1]);
    expect(player.state.mediaCommand, same(watchCommand));

    await player.close();
    expect(
        PlaybackSession.decode(
                database.getSettings(playbackSessionSetting)?.value)
            ?.currentId,
        'watch');
    expect(
        PlaybackSession.decode(
                database.getSettings(suspendedMusicSessionSetting)?.value)
            ?.currentId,
        ids[1]);
    player = await createPlayer();
    await player.reloadForProfile();
    expect(player.state.isHidden, isTrue);
    expect(player.state.hasVideo, isFalse);
    expect(player.suspendedMusicSession?.currentId, ids[1]);

    await player.resumeSession();
    expect(player.state.currentQueueId, 'watch');
    expect(await player.resumeSuspendedMusic(), isTrue);
    expect(player.state.currentQueueId, ids[1]);
    expect(player.state.startAt, position);
    expect(player.state.playedVideos, [ids[0]]);
    expect(player.state.playQueue, [ids[3], ids[2]]);
    expect(player.playlistReference, playlist);
    expect(player.musicRequests.single.videoId, 'requested');
    expect(player.suspendedMusicSession, isNull);
  });

  test('a separate Watch route preserves the Music route checkpoint', () async {
    final music = await createPlayer();
    await music.playVideo([_song('album-song'), _song('album-next')],
        queueTitle: 'Album', fromMusic: true);
    const position = Duration(milliseconds: 4100);
    music.seek(position);
    await music.close();

    final player = await createPlayer();
    await player.playVideo([watch], audio: false);

    expect(player.state.currentQueueId, 'watch');
    expect(player.suspendedMusicSession?.queueTitle, 'Album');
    expect(player.suspendedMusicSession?.position, position);
    expect(await player.resumeSuspendedMusic(), isTrue);
    expect(player.state.currentQueueId, 'album-song');
    expect(player.state.playQueue, ['album-next']);
  });

  test('a departing Music route can still suspend its current position',
      () async {
    final music = await createPlayer();
    final player = await createPlayer();
    await music.playVideo([_song('route-song')], fromMusic: true);
    const position = Duration(milliseconds: 4775);
    music.seek(position);

    final closing = music.close();
    await player.playVideo([watch], audio: false);
    await closing;

    expect(player.state.currentQueueId, 'watch');
    expect(player.suspendedMusicSession?.currentId, 'route-song');
    expect(player.suspendedMusicSession?.position, position);
  });

  test('clearing local history clears the durable Music preview', () async {
    final player = await createPlayer();
    await player.playVideo([_song('heard')], fromMusic: true);
    await player.playVideo([watch], audio: false);
    await player.close();

    await database.clearLocalHistory();
    final restored = await createPlayer();
    expect(restored.suspendedMusicSession, isNull);
    expect(await restored.resumeSuspendedMusic(), isFalse);
  });

  for (final remember in [true, false]) {
    for (final operation in ['delete', 'clear', 'merge', 'replace']) {
      test(
          '$operation invalidates visible suspended Music (remember=$remember)',
          () async {
        final backup = await database.exportBackup();
        await settings.setMusicRememberQueueAfterRestart(remember);
        final player = await createPlayer();
        await player.playVideo([_song('forgotten')], fromMusic: true);
        await player.playVideo([watch], audio: false);
        expect(player.suspendedMusicSession?.currentId, 'forgotten');

        final visible = <String?>[];
        void observe() => visible.add(player.suspendedMusicSession?.currentId);
        player.suspendedMusicRevision.addListener(observe);
        addTearDown(
            () => player.suspendedMusicRevision.removeListener(observe));
        await switch (operation) {
          'delete' => database.deleteLocalHistory('forgotten'),
          'clear' => database.clearLocalHistory(),
          _ => database.restoreBackup(backup, replace: operation == 'replace'),
        };
        expect(visible, isNotEmpty);
        expect(visible, everyElement(isNull));
        expect(await player.resumeSuspendedMusic(), isFalse);
        expect(player.state.currentQueueId, 'watch');

        await settings.setMusicRememberQueueAfterRestart(true);
        expect(player.suspendedMusicSession, isNull);
        expect(database.getSettings(suspendedMusicSessionSetting)?.value,
            anyOf(isNull, isEmpty));
      });
    }

    test(
        'TV route dismissal keeps the same download source (remember=$remember)',
        () async {
      app_main.isTv = true;
      addTearDown(() => app_main.isTv = false);
      await settings.setMusicRememberQueueAfterRestart(remember);
      const original = DownloadedVideo(
          videoId: 'route-download',
          title: 'From downloaded history',
          lengthSeconds: 120,
          quality: 'original',
          musicMetadata: _music,
          audioOnly: true,
          downloadComplete: true);
      await database.upsertDownload(original);
      final music = await createPlayer(fromMusic: true);
      await music.playOfflineVideos([original], fromMusic: true);
      const position = Duration(milliseconds: 15775);
      music.seek(position);
      await music.close();

      final player = await createPlayer();
      await player.playVideo([watch], audio: false);
      final paused = player.suspendedMusicSession!;
      expect(paused.currentId, original.videoId);
      expect(paused.position, position);
      expect(paused.offlineFingerprints, contains(original.videoId));
      final stored = database.getSettings(suspendedMusicSessionSetting)?.value;
      expect(stored?.isNotEmpty ?? false, remember);

      await database.upsertDownload(original.copyWith(quality: 'replacement'));
      expect(await player.resumeSuspendedMusic(), isFalse);
      expect(player.state.currentQueueId, 'watch');
      await database.upsertDownload(original);
      expect(await player.resumeSuspendedMusic(), isTrue);
      expect(player.state.startAt, position);
    });
  }

  for (final downloaded in [false, true]) {
    test('dismissing a departed TV queue clears its duplicate ($downloaded)',
        () async {
      app_main.isTv = true;
      addTearDown(() => app_main.isTv = false);
      final music = await createPlayer(fromMusic: true);
      const id = 'dismissed-tv-song';
      if (downloaded) {
        const track = DownloadedVideo(
            videoId: id,
            title: 'Downloaded song',
            lengthSeconds: 120,
            quality: 'audio',
            musicMetadata: _music,
            audioOnly: true,
            downloadComplete: true);
        await database.upsertDownload(track);
        await music.playOfflineVideos([track]);
      } else {
        await music.playVideo([_song(id)], fromMusic: true);
      }
      await music.close();

      final player = await createPlayer();
      expect(player.suspendedMusicSession?.currentId, id);
      expect(player.savedSession?.currentId, id);
      if (downloaded) {
        expect(player.suspendedMusicSession?.offlineFingerprints, contains(id));
        expect(player.savedSession?.offlineFingerprints, isEmpty);
      }
      await player.discardSuspendedMusic();
      expect(player.savedSession, isNull);
      await player.playVideo([watch], audio: false);
      expect(player.suspendedMusicSession, isNull);
    });
  }

  test('history deletion follows a pending checkpoint and blocks stale capture',
      () async {
    final player = await createPlayer();
    await player.playVideo([_song('before-clear')], fromMusic: true);
    final blocked = Completer<void>();
    final release = Completer<void>();
    unawaited(PlaybackSessionPersistence.enqueue(() {
      blocked.complete();
      return release.future;
    }));
    await blocked.future;

    late Future<void> clearing;
    try {
      final watching = player.playVideo([watch], audio: false);
      expect(player.suspendedMusicSession?.currentId, 'before-clear');
      clearing = database.clearLocalHistory();
      expect(player.suspendedMusicSession, isNull);
      // The preview stays hidden while the already queued save waits to run.
      expect(await player.resumeSuspendedMusic(), isFalse);
      await watching;
    } finally {
      release.complete();
    }
    await clearing;
    await PlaybackSessionPersistence.pendingWrites;
    expect(database.getSettings(suspendedMusicSessionSetting)?.value, isNull);
    expect(player.suspendedMusicSession, isNull);

    await player.playVideo([_song('mounted-before-reset')], fromMusic: true);
    await database.clearLocalHistory();
    await player.playVideo([watch], audio: false);
    expect(player.suspendedMusicSession, isNull);
    await player.playVideo([_song('new-after-reset')], fromMusic: true);
    await player.playVideo([watch], audio: false);
    expect(player.suspendedMusicSession?.currentId, 'new-after-reset');
  });

  test('clearing a different profile preserves its neighbor Music checkpoint',
      () async {
    final other = await database.createProfile('Neighbor');
    final player = await createPlayer();
    await player.playVideo([_song('original-profile')], fromMusic: true);
    await player.playVideo([watch], audio: false);
    await database.forProfile(other.id).clearLocalHistory();
    expect(player.suspendedMusicSession?.currentId, 'original-profile');
  });

  test('mixed Downloads autoplay preserves the intentionally parked queue',
      () async {
    final player = await createPlayer();
    const video = DownloadedVideo(
        videoId: 'downloaded-watch',
        title: 'Downloaded video',
        lengthSeconds: 120,
        quality: 'video',
        downloadComplete: true);
    const audio = DownloadedVideo(
        videoId: 'incidental-audio',
        title: 'Incidental audio',
        lengthSeconds: 120,
        quality: 'audio',
        musicMetadata: _music,
        audioOnly: true,
        downloadComplete: true);
    await database.upsertDownload(video);
    await database.upsertDownload(audio);
    await player.playVideo([_song('intentional-queue')], fromMusic: true);
    final position = const Duration(milliseconds: 12375);
    player.seek(position);
    await player.playOfflineVideos([video, audio]);
    expect(player.state.currentQueueId, video.videoId);
    expect(player.suspendedMusicSession?.currentId, 'intentional-queue');

    final advanced = player.stream
        .firstWhere((state) => state.currentQueueId == audio.videoId);
    player.playNext(userInitiated: false);
    await advanced.timeout(const Duration(seconds: 3));
    expect(player.state.isAudio, isTrue);
    expect(player.suspendedMusicSession?.currentId, 'intentional-queue');

    await player.playVideo([watch], audio: false);
    expect(player.suspendedMusicSession?.currentId, 'intentional-queue');
    expect(player.suspendedMusicSession?.position, position);
  });

  test(
      'dismissing a paused queue preserves the current checkpoint for the same song',
      () async {
    final player = await createPlayer();
    const video = DownloadedVideo(
        videoId: 'downloaded-watch',
        title: 'Downloaded video',
        lengthSeconds: 120,
        quality: 'video',
        downloadComplete: true);
    const audio = DownloadedVideo(
        videoId: 'shared-song',
        title: 'Downloaded song',
        lengthSeconds: 120,
        quality: 'audio',
        musicMetadata: _music,
        audioOnly: true,
        downloadComplete: true);
    await database.upsertDownload(video);
    await database.upsertDownload(audio);
    await player.playVideo([_song(audio.videoId), _song('old-queue-tail')],
        fromMusic: true);
    await player.playOfflineVideos([video, audio]);
    await player.skipToVideo(1);
    expect(player.state.currentQueueId, audio.videoId);
    await Future<void>.delayed(Duration.zero);
    await PlaybackSessionPersistence.pendingWrites;
    expect(player.suspendedMusicSession?.currentId, audio.videoId);
    expect(player.savedSession?.currentId, audio.videoId);
    expect(player.savedSession?.offlineIds, [video.videoId, audio.videoId]);

    await player.discardSuspendedMusic();

    expect(player.suspendedMusicSession, isNull);
    expect(player.savedSession?.offlineIds, [video.videoId, audio.videoId]);
  });

  test('replacing or dismissing suspended Music keeps Watch state coherent',
      () async {
    final player = await createPlayer();
    await player.playVideo([_song('first')], fromMusic: true);
    await player.playVideo([watch], audio: false);
    expect(player.suspendedMusicSession?.currentId, 'first');
    final watchCommand = player.state.mediaCommand;
    await player.discardSuspendedMusic();
    expect(player.suspendedMusicSession, isNull);
    expect(await player.resumeSuspendedMusic(), isFalse);
    expect(player.state.mediaCommand, same(watchCommand));

    await player.playVideo([_song('second')], fromMusic: true);
    await player.playVideo([watch], audio: false);
    expect(player.suspendedMusicSession?.currentId, 'second');
    await player.playVideo([_song('replacement')], fromMusic: true);
    expect(player.suspendedMusicSession, isNull);
    expect(player.state.currentQueueId, 'replacement');
  });

  test('dismissing while Play resolves cannot interrupt Watch', () async {
    final player = await createPlayer();
    await player.playVideo([_song('held')], fromMusic: true);
    await player.playVideo([watch], audio: false, playing: true);
    final watchCommand = player.state.mediaCommand;
    final loading = Completer<void>();
    final response = Completer<Video>();
    (service as _MusicService).heldSong = () {
      loading.complete();
      return response.future;
    };

    final resuming = player.resumeSuspendedMusic();
    await loading.future;
    await player.discardSuspendedMusic();
    response.complete(_song('held'));

    expect(await resuming, isFalse);
    expect(player.suspendedMusicSession, isNull);
    expect(player.state.currentQueueId, 'watch');
    expect(player.state.mediaCommand, same(watchCommand));
    expect(player.requestedPlaying, isTrue);
  });

  test('the held Music session follows its profile and restart preference',
      () async {
    final player = await createPlayer();
    final other = await database.createProfile('Second listener');
    await player.playVideo([_song('original')], fromMusic: true);
    await player.playVideo([watch], audio: false);
    await player.prepareForProfileSwitch();
    await database.useProfile(other.id);
    await player.reloadForProfile();
    expect(player.suspendedMusicSession, isNull);
    expect(await player.resumeSuspendedMusic(), isFalse);

    await player.prepareForProfileSwitch();
    await database.useProfile('default');
    await player.reloadForProfile();
    expect(player.suspendedMusicSession?.currentId, 'original');
    await settings.setMusicRememberQueueAfterRestart(false);
    expect(database.getSettings(suspendedMusicSessionSetting)?.value, '');
    expect(player.suspendedMusicSession?.currentId, 'original');
    await player.discardSuspendedMusic();
    expect(player.suspendedMusicSession, isNull);
  });

  test('an unavailable suspended download cannot replace a Watch video',
      () async {
    final player = await createPlayer();
    const download = DownloadedVideo(
        videoId: 'suspended-download',
        title: 'Downloaded song',
        lengthSeconds: 120,
        quality: 'audio',
        musicMetadata: _music,
        audioOnly: true,
        downloadComplete: true);
    await database.upsertDownload(download);
    await player.playOfflineVideos([download], fromMusic: true);
    player.seek(const Duration(seconds: 13));
    await player.playVideo([watch], audio: false, playing: true);
    expect(player.suspendedMusicEntry?.videoId, download.videoId);
    final watchCommand = player.state.mediaCommand;
    await database.upsertDownload(download.copyWith(quality: 'replacement'));

    expect(await player.resumeSuspendedMusic(), isFalse);
    expect(player.state.currentQueueId, 'watch');
    expect(player.state.mediaCommand, same(watchCommand));
    expect(player.requestedPlaying, isTrue);
  });

  test('switch and restart keep the duplicate, playhead, order and source',
      () async {
    var player = await createPlayer();
    const source = PlaylistReference(
      kind: PlaylistSourceKind.public,
      playlistId: 'PLoriginal',
      profileId: 'default',
      displayTitle: 'Original playlist',
    );
    await player.playPlaylist(
      [_song('repeat'), _song('repeat'), _song('third'), _song('fourth')],
      reference: source,
      fromMusic: true,
      startIndex: 1,
    );
    final occurrences = player.state.videos.map(playbackQueueId).toList();
    final sourceKey = musicPlaylistRecommendationKey(source);
    final recommendationSources = {
      for (final id in occurrences) id: sourceKey,
    };
    expect(occurrences[0], isNot(occurrences[1]));
    player.moveQueueOccurrence(occurrences[3], beforeId: occurrences[2]);
    final sourceOrder = player.state.videos.map(playbackQueueId).toList();
    final upcoming = [occurrences[3], occurrences[2]];
    const firstPosition = Duration(milliseconds: 23125);
    player.seek(firstPosition);
    expect(player.canSaveNamedMusicQueue, isTrue);
    final first = (await player.saveNamedMusicQueue('Evening'))!;
    expect(first.snapshot.currentId, occurrences[1]);
    expect(first.snapshot.position, firstPosition);
    expect(first.snapshot.playlistReference, source);
    expect(first.snapshot.musicRecommendationSources, recommendationSources);
    expect(player.activeNamedMusicQueueId, first.id);

    // This edit occurs within the current periodic checkpoint interval.
    const lastPosition = Duration(milliseconds: 23875);
    player.seek(lastPosition);
    await player.playVideo([_song('another')], fromMusic: true);
    final second = (await player.saveNamedMusicQueue('Morning'))!;
    expect(second.snapshot.musicRecommendationSources, isEmpty);
    expect(second.id, isNot(first.id));
    expect(player.activeNamedMusicQueueId, second.id);

    Future<void> checkResume() async {
      expect(await player.resumeNamedMusicQueue(first.id),
          NamedMusicQueueResumeResult.restored);
      expect(player.activeNamedMusicQueueId, first.id);
      expect(player.state.currentQueueId, occurrences[1]);
      expect(player.state.currentlyPlaying?.videoId, 'repeat');
      expect(player.state.position, lastPosition);
      expect(player.state.startAt, lastPosition);
      expect(player.state.videos.map(playbackQueueId), sourceOrder);
      expect(player.state.playedVideos, [occurrences[0]]);
      expect(player.state.playQueue, upcoming);
      expect(player.playlistReference, source);
      expect(
          player.captureMusicPlaybackCheckpoint()?.musicRecommendationSources,
          recommendationSources);
    }

    await checkResume();
    await player.close();
    player = await createPlayer();
    await player.reloadForProfile();
    expect(player.state.isHidden, isTrue);
    expect(player.state.hasVideo, isFalse);
    expect(player.activeNamedMusicQueueId, first.id);
    expect(player.namedMusicQueues.map((queue) => queue.name),
        unorderedEquals(['Evening', 'Morning']));
    await checkResume();
  });

  test('a missing current download leaves the other named queue active',
      () async {
    final player = await createPlayer();
    const download = DownloadedVideo(
      videoId: 'saved',
      title: 'Saved track',
      lengthSeconds: 120,
      quality: 'audio',
      musicMetadata: _music,
      audioOnly: true,
      downloadComplete: true,
    );
    final next = download.copyWith(videoId: 'still-available');
    for (final file in [download, next]) {
      await database.upsertDownload(file);
    }
    await player.playOfflineVideos([download, next], fromMusic: true);
    final offline = (await player.saveNamedMusicQueue('Offline'))!;
    await player.playVideo([_song('playing')], fromMusic: true);
    final active = (await player.saveNamedMusicQueue('Playing'))!;
    const position = Duration(milliseconds: 15300);
    player.seek(position);
    final command = player.state.mediaCommand;
    await database.deleteDownload(download);

    expect(await player.resumeNamedMusicQueue(offline.id),
        NamedMusicQueueResumeResult.unavailable);
    expect(player.activeNamedMusicQueueId, active.id);
    expect(player.state.currentQueueId, 'playing');
    expect(player.state.position, position);
    expect(player.state.mediaCommand, same(command));
    expect(player.namedMusicQueues.map((queue) => queue.id),
        unorderedEquals([offline.id, active.id]));

    await database
        .upsertDownload(download.copyWith(quality: 'other-rendition'));
    expect(await player.resumeNamedMusicQueue(offline.id),
        NamedMusicQueueResumeResult.unavailable);
    expect(player.state.currentQueueId, 'playing');

    await database.upsertDownload(download);
    await database.deleteDownload(next);
    expect(await player.resumeNamedMusicQueue(offline.id),
        NamedMusicQueueResumeResult.restored);
    expect(player.state.currentQueueId, download.videoId);
    expect(player.state.playQueue, isEmpty);
  });

  test('named queue IDs and active selection are scoped to the profile',
      () async {
    final player = await createPlayer();
    final other = await database.createProfile('Second listener');
    await player.playVideo([_song('only-default')], fromMusic: true);
    final personal = (await player.saveNamedMusicQueue('Favorites'))!;

    await player.prepareForProfileSwitch();
    await database.useProfile(other.id);
    await player.reloadForProfile();
    expect(player.namedMusicQueues, isEmpty);
    expect(player.activeNamedMusicQueueId, isNull);
    expect(await player.resumeNamedMusicQueue(personal.id),
        NamedMusicQueueResumeResult.unavailable);

    await player.playVideo([_song('only-second')], fromMusic: true);
    final theirs = (await player.saveNamedMusicQueue('Favorites'))!;
    expect(theirs.id, isNot(personal.id));
    await player.prepareForProfileSwitch();
    await database.useProfile('default');
    await player.reloadForProfile();
    expect(player.namedMusicQueues.single.id, personal.id);
    expect(player.activeNamedMusicQueueId, personal.id);
    expect(player.state.hasVideo, isFalse);
    expect(await player.resumeNamedMusicQueue(theirs.id),
        NamedMusicQueueResumeResult.unavailable);
  });

  test('a legacy Music session is copied once and continues to restore',
      () async {
    final oldSnapshot = PlaybackSession(
      videos: [_song('old-song'), _song('next-song')],
      currentId: 'old-song',
      seconds: 19,
      next: ['next-song'],
      audio: true,
    );
    final legacy = jsonDecode(oldSnapshot.encode()) as Map<String, dynamic>;
    legacy['version'] = 1;
    legacy.remove('musicHistoryEntries');
    final encoded = jsonEncode(legacy);
    await database.saveSetting(SettingsValue(playbackSessionSetting, encoded));
    final player = await createPlayer();
    await player.reloadForProfile();
    await database.settingsStore
        .record(namedMusicQueuesSetting)
        .onSnapshot(database.db)
        .firstWhere((record) => record != null)
        .timeout(const Duration(seconds: 5));

    final migrated = player.namedMusicQueues.single;
    expect(migrated.usesDefaultName, isTrue);
    expect(migrated.snapshot.currentId, 'old-song');
    expect(migrated.snapshot.position, const Duration(seconds: 19));
    expect(migrated.snapshot.next, ['next-song']);
    expect(player.state.startAt, const Duration(seconds: 19));
    expect(player.state.hasVideo, isFalse);
    expect(database.getSettings(playbackSessionSetting)?.value, encoded);
    expect(await player.renameNamedMusicQueue(migrated.id, 'Renamed'), isTrue);
    expect(player.namedMusicQueues.single.name, 'Renamed');
    expect(await player.deleteNamedMusicQueue(migrated.id), isTrue);
    await player.reloadForProfile();
    expect(player.namedMusicQueues, isEmpty);
    expect(player.savedSession?.currentId, 'old-song');
  });
}
