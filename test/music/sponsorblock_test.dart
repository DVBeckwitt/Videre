import 'dart:async';
import 'package:audio_session/audio_session.dart';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/music_ab_repeat.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _SponsorService extends Service {
  List<SponsorSegment> segments = [];
  Completer<List<SponsorSegment>>? pending;
  bool fails = false;
  final requests = <({String id, List<SponsorSegmentType> categories})>[];

  @override
  Future<List<SponsorSegment>> getSponsorSegments(
      String videoId, List<SponsorSegmentType> categories) async {
    requests.add((id: videoId, categories: categories));
    if (fails) throw StateError('SponsorBlock unavailable');
    if (pending != null) return pending!.future;
    return segments;
  }
}

class _SponsorPlayer extends TestPlayerCubit {
  _SponsorPlayer(super.initialState, super.settings);

  bool seekAvailable = true;
  @override
  bool get canSeekCurrentMedia => seekAvailable && super.canSeekCurrentMedia;

  void seed(Video video) => emit(state.copyWith(
      videos: [video],
      currentlyPlaying: video,
      offlineVideos: [],
      offlineCurrentlyPlaying: null,
      isAudio: video.musicMetadata != null,
      isPlaying: true,
      position: Duration.zero));

  void seedOffline(List<SponsorSegment> segments, {String? editSignature}) {
    final download = DownloadedVideo(
        videoId: song.videoId,
        title: 'Song',
        lengthSeconds: 60,
        quality: 'audio',
        audioOnly: true,
        downloadComplete: true,
        musicMetadata: song.musicMetadata,
        sponsorEditSignature: editSignature,
        sponsorSegments: segments);
    emit(state.copyWith(
        currentlyPlaying: null,
        videos: [],
        offlineCurrentlyPlaying: download,
        offlineVideos: [download],
        isAudio: true,
        isPlaying: true,
        position: Duration.zero));
  }

  // These tests exercise segment admission and seeking, independently of history.
  @override
  Future<void> saveProgress(int timeInSeconds) async {}
}

SponsorSegment segment(double start, double end,
        {SponsorSegmentType category = SponsorSegmentType.sponsor,
        String action = 'skip'}) =>
    SponsorSegment(action, [start, end], category);

const song = Video(
    videoId: 'sOnqjkJTMaA',
    lengthSeconds: 60,
    musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Service previousService;
  late _SponsorService source;
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late _SponsorPlayer player;

  setUp(() async {
    previousService = service;
    service = source = _SponsorService();
    db = await SembastSqfDb.createInMemory();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    await settings.setUseSponsorBlock(true);
    player = _SponsorPlayer(PlayerState.init(null), settings)..seed(song);
  });

  tearDown(() async {
    app_main.isTv = false;
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
    service = previousService;
  });

  for (final tv in [false, true]) {
    test('Music skips exact sponsor interval on ${tv ? 'TV' : 'phone'}',
        () async {
      app_main.isTv = tv;
      player.seed(song.copyWith(queueEntryId: '${song.videoId}#2'));
      source.segments = [segment(10.25, 12.75)];
      await player.setSponsorBlock();
      expect(source.requests.single.id, song.videoId);
      expect(source.requests.single.categories,
          [SponsorSegmentType.sponsor, SponsorSegmentType.musicOffTopic]);

      await player.onProgress(const Duration(milliseconds: 10200));
      expect(player.state.position, const Duration(milliseconds: 10200));
      await player.onProgress(const Duration(milliseconds: 10250));
      expect(player.state.mediaCommand?.type, MediaCommandType.seek);
      expect(player.state.position, const Duration(milliseconds: 12750));
      expect(player.state.mediaEvent.type, MediaEventType.sponsorSkipped);
    });
  }

  test('overlapping segments skip once to the combined end', () async {
    source.segments = [segment(15, 25), segment(10, 20), segment(25, 26)];
    await player.setSponsorBlock();
    await player.onProgress(const Duration(seconds: 10));
    expect(player.state.position, const Duration(seconds: 26));
    final seek = player.state.mediaCommand;
    await player.onProgress(const Duration(seconds: 26));
    expect(identical(player.state.mediaCommand, seek), isTrue);
  });

  test('stale progress after an automatic skip cannot seek the decoder again',
      () async {
    source.segments = [segment(10, 17.75), segment(19, 21)];
    await player.setSponsorBlock();
    await player.onProgress(const Duration(seconds: 11));
    final firstSeek = player.state.mediaCommand!;
    final notice = player.sponsorSkipNotice.value!;

    // Audio reports its target optimistically. Native samples from before
    // the seek, or just short of that target, can still follow.
    for (final ms in [17750, 11200, 17740, 17749, 18500]) {
      await player.onProgress(Duration(milliseconds: ms));
      expect(player.state.mediaCommand, same(firstSeek));
      expect(player.sponsorSkipNotice.value, same(notice));
    }

    await player.onProgress(const Duration(seconds: 19));
    final secondSeek = player.state.mediaCommand!;
    expect(secondSeek.value, const Duration(seconds: 21));
    await player.onProgress(const Duration(seconds: 17));
    expect(player.state.mediaCommand, same(secondSeek));

    player.seek(const Duration(seconds: 9));
    await player.onProgress(const Duration(seconds: 11));
    expect(player.state.mediaCommand, isNot(same(firstSeek)));
    expect(player.state.position, const Duration(milliseconds: 17750));
    expect(player.sponsorSkipNotice.value, isNot(same(notice)));
  });

  test('late sponsor progress cannot undo a forward user seek', () async {
    source.segments = [segment(10, 20), segment(42, 47)];
    await player.setSponsorBlock();
    await player.onProgress(const Duration(seconds: 9));
    player.seek(const Duration(seconds: 40));
    final scrub = player.state.mediaCommand;
    await player.onProgress(const Duration(seconds: 40));
    await player.onProgress(const Duration(seconds: 10));
    expect(player.state.mediaCommand, same(scrub));
    expect(player.sponsorSkipNotice.value, isNull);
    await player.onProgress(const Duration(seconds: 42));
    expect(player.state.mediaCommand?.value, const Duration(seconds: 47));
    player.seek(const Duration(seconds: 12));
    await player.onProgress(const Duration(seconds: 12));
    expect(player.state.mediaCommand?.value, const Duration(seconds: 20));
  });

  test('dismissing a skip leaves transport and subsequent notices intact',
      () async {
    source.segments = [segment(10, 15), segment(20, 25)];
    await player.setSponsorBlock();
    await player.onProgress(const Duration(seconds: 10));
    final firstNotice = player.sponsorSkipNotice.value!;
    final seek = player.state.mediaCommand;

    player.dismissSponsorSkipNotice(firstNotice);
    expect(player.sponsorSkipNotice.value, isNull);
    expect(player.playSponsorOnce(firstNotice), isFalse);
    await player.onProgress(const Duration(seconds: 11));
    expect(player.state.mediaCommand, same(seek));

    await player.onProgress(const Duration(seconds: 20));
    final secondNotice = player.sponsorSkipNotice.value!;
    player.dismissSponsorSkipNotice(firstNotice);
    expect(player.sponsorSkipNotice.value, same(secondNotice));
  });

  test('late sponsor progress cannot rewind a completed Play once', () async {
    source.segments = [segment(10, 20)];
    await player.setSponsorBlock();
    await player.onProgress(const Duration(seconds: 10));
    expect(player.playSponsorOnce(player.sponsorSkipNotice.value!), isTrue);
    await player.onProgress(const Duration(seconds: 11));
    await player.onProgress(const Duration(seconds: 21));
    final command = player.state.mediaCommand;
    await player.onProgress(const Duration(milliseconds: 19800));
    expect(player.state.mediaCommand, same(command));
    expect(player.sponsorSkipNotice.value, isNull);
  });

  test('a queued position cannot undo a backward scrub into an earlier passage',
      () async {
    source.segments = [segment(19, 21), segment(42, 47)];
    await player.setSponsorBlock();
    await player.onProgress(const Duration(seconds: 48));
    player.seek(const Duration(seconds: 9));
    final scrub = player.state.mediaCommand;
    await player.onProgress(const Duration(seconds: 9));
    await player.onProgress(const Duration(seconds: 46));
    expect(player.state.mediaCommand, same(scrub));
    for (var second = 10; second <= 19; second++) {
      await player.onProgress(Duration(seconds: second));
    }
    final firstValidSkip = player.state.mediaCommand;
    expect(firstValidSkip?.value, const Duration(seconds: 21));
    await player.onProgress(const Duration(seconds: 46));
    expect(player.state.mediaCommand, same(firstValidSkip));
    for (var second = 21; second <= 42; second++) {
      await player.onProgress(Duration(seconds: second));
    }
    expect(player.state.mediaCommand?.value, const Duration(seconds: 47));
  });

  test('confirmed Music progress after skipped silence rearms sponsor skips',
      () async {
    source.segments = [segment(42, 47)];
    await player.setSponsorBlock();
    await player.onProgress(const Duration(seconds: 48));
    player.seek(const Duration(seconds: 9));
    final scrub = player.state.mediaCommand;
    await player.onProgress(const Duration(seconds: 46));
    expect(player.state.mediaCommand, same(scrub));
    player.setEvent(const MediaEvent(
        state: MediaState.playing,
        type: MediaEventType.playbackSample,
        value: Duration(seconds: 43)));
    await player.onProgress(const Duration(seconds: 43));
    expect(player.state.mediaCommand?.value, const Duration(seconds: 47));
  });

  for (final audio in [true, false]) {
    test('Play once replays a merged skip once in ${audio ? 'Music' : 'Video'}',
        () async {
      player.seed(audio ? song : song.copyWith(musicMetadata: null));
      source.segments = [
        segment(10.25, 15),
        segment(13, 17.75, category: SponsorSegmentType.musicOffTopic),
        segment(20, 22),
      ];
      await player.setSponsorBlock();
      await player.onProgress(const Duration(seconds: 11));
      final skipped = player.sponsorSkipNotice.value!;
      expect(skipped.canReplay, isTrue);
      expect((skipped.startMs, skipped.endMs), (10250, 17750));
      expect(
          skipped.categories,
          unorderedEquals(
              [SponsorSegmentType.sponsor, SponsorSegmentType.musicOffTopic]));
      expect(player.state.position, const Duration(milliseconds: 17750));

      player.pause();
      expect(player.playSponsorOnce(skipped), isTrue);
      expect(player.state.position, const Duration(milliseconds: 10250));
      expect(player.requestedPlaying, isTrue);
      expect(player.sponsorSkipNotice.value, isNull);
      expect(player.playSponsorOnce(skipped), isFalse);

      // A queued decoder tick from before the backward seek can still arrive.
      await player.onProgress(const Duration(milliseconds: 17750));
      for (final ms in [10250, 13000, 15000, 17749, 17750]) {
        await player.onProgress(Duration(milliseconds: ms));
        expect(player.state.position, Duration(milliseconds: ms));
        expect(player.sponsorSkipNotice.value, isNull);
      }
      await player.onProgress(const Duration(seconds: 20));
      expect(player.state.position, const Duration(seconds: 22));
      final later = player.sponsorSkipNotice.value!;
      expect(later.categories, [SponsorSegmentType.sponsor]);
      expect(player.playSponsorOnce(skipped), isFalse);
      player.seek(const Duration(seconds: 11));
      expect(player.sponsorSkipNotice.value, isNull);
      expect(player.playSponsorOnce(later), isFalse);
      await player.onProgress(const Duration(seconds: 11));
      expect(player.state.position, const Duration(milliseconds: 17750));
      expect(db.getSettings(SponsorSegmentType.sponsor.settingsName()), isNull);
      expect(db.getSettings(SponsorSegmentType.musicOffTopic.settingsName()),
          isNull);
    });
  }

  test('an active A–B loop owns its passage until the listener clears it',
      () async {
    source.segments = [segment(10, 20)];
    await player.setSponsorBlock();
    player.reportMusicAbRepeatControls(MusicAbRepeatControls(
      generation: player.backendPlaybackGeneration,
      sourceRevision: 1,
      start: const Duration(seconds: 8),
      end: const Duration(seconds: 14),
      mark: () => false,
      clear: () {},
    ));
    await player.onProgress(const Duration(seconds: 11));
    expect(player.state.position, const Duration(seconds: 11));
    expect(player.sponsorSkipNotice.value, isNull);

    player.reportMusicAbRepeatControls(null);
    await player.onProgress(const Duration(seconds: 12));
    final notice = player.sponsorSkipNotice.value!;
    expect(player.state.position, const Duration(seconds: 20));
    expect(player.playSponsorOnce(notice), isTrue);
    expect(player.state.position, const Duration(seconds: 10));
  });

  test('a user seek within the replayed interval restores normal skipping',
      () async {
    source.segments = [segment(10, 20)];
    await player.setSponsorBlock();
    await player.onProgress(const Duration(seconds: 11));
    expect(player.playSponsorOnce(player.sponsorSkipNotice.value!), isTrue);
    await player.onProgress(const Duration(seconds: 11));
    player.seek(const Duration(seconds: 15));
    await player.onProgress(const Duration(seconds: 15));
    expect(player.state.position, const Duration(seconds: 20));
    expect(player.sponsorSkipNotice.value, isNotNull);
  });

  test('replacing the media source on the same occurrence expires its action',
      () async {
    final original =
        song.copyWith(queueEntryId: 'first', playbackSourceId: Object());
    player.seed(original);
    source.segments = [segment(5, 10)];
    await player.setSponsorBlock();
    await player.onProgress(const Duration(seconds: 5));
    final skipped = player.sponsorSkipNotice.value!;

    player.seed(original.copyWith(playbackSourceId: Object()));
    expect(player.state.currentQueueId, 'first');
    expect(player.sponsorSkipNotice.value, isNull);
    expect(player.playSponsorOnce(skipped), isFalse);
    expect(player.state.position, Duration.zero);
  });

  test('a source without seek support cannot offer or execute Play once',
      () async {
    source.segments = [segment(10, 20)];
    await player.setSponsorBlock();
    await player.onProgress(const Duration(seconds: 11));
    final oldNotice = player.sponsorSkipNotice.value!;
    player.seekAvailable = false;
    expect(player.playSponsorOnce(oldNotice), isFalse);
    final command = player.state.mediaCommand;
    await player.onProgress(const Duration(seconds: 11));
    expect(player.state.mediaCommand, same(command));
    expect(player.sponsorSkipNotice.value?.canReplay ?? false, isFalse);
  });

  test('end segments skip without looping or adding extra song time', () async {
    source.segments = [segment(58.5, 60.5)];
    await player.setSponsorBlock();
    await player.onProgress(const Duration(milliseconds: 58750));
    expect(player.state.position, const Duration(seconds: 60));
    final seek = player.state.mediaCommand;
    await player.onProgress(const Duration(seconds: 60));
    expect(identical(player.state.mediaCommand, seek), isTrue);
  });

  for (final terminal in [MediaState.completed, MediaState.error]) {
    test('late progress after ${terminal.name} cannot replay a closing segment',
        () async {
      source.segments = [segment(57, 59)];
      await player.setSponsorBlock();
      await player.onProgress(const Duration(seconds: 57));
      player.setEvent(MediaEvent(state: terminal));
      final stopped = player.state.mediaCommand;
      player.setEvent(const MediaEvent(
          state: MediaState.playing,
          type: MediaEventType.progress,
          value: Duration(seconds: 58)));
      await Future<void>.delayed(Duration.zero);
      expect(player.state.mediaCommand, same(stopped));
      expect(player.sponsorSkipNotice.value, isNull);

      player.seek(const Duration(seconds: 56));
      player.setEvent(const MediaEvent(state: MediaState.ready));
      await player.onProgress(const Duration(seconds: 57));
      expect(player.state.position, const Duration(seconds: 59));
    });
  }

  test('malformed or unsupported segments cannot interrupt playback', () async {
    source.segments = [
      SponsorSegment('skip', [], SponsorSegmentType.sponsor),
      SponsorSegment('skip', [1], SponsorSegmentType.sponsor),
      segment(double.nan, 5),
      segment(1, double.infinity),
      segment(-1, 5),
      segment(7, 7),
      segment(8, 7),
      segment(60, 70),
      segment(1, 5, action: 'mute'),
      segment(20, 22),
    ];
    await expectLater(player.setSponsorBlock(), completes);
    expect(player.state.sponsorSegments, hasLength(1));
    await player.onProgress(const Duration(seconds: 21));
    expect(player.state.position, const Duration(seconds: 22));
  });

  test('non-music sections skip by default and respect explicit opt-out',
      () async {
    source.segments = [
      segment(1, 5, category: SponsorSegmentType.musicOffTopic),
      segment(10, 12),
    ];
    await player.setSponsorBlock();
    expect(source.requests.single.categories,
        [SponsorSegmentType.sponsor, SponsorSegmentType.musicOffTopic]);
    await player.onProgress(const Duration(seconds: 2));
    expect(player.state.position, const Duration(seconds: 5));

    await settings.saveSetting(SettingsValue(
        SponsorSegmentType.musicOffTopic.settingsName(), 'false'));
    await player.setSponsorBlock();
    expect(source.requests.last.categories, [SponsorSegmentType.sponsor]);
    await player.onProgress(const Duration(seconds: 2));
    expect(player.state.position, const Duration(seconds: 2));
    await player.onProgress(const Duration(seconds: 10));
    expect(player.state.position, const Duration(seconds: 12));
  });

  test('disabling all categories makes no request and clears existing segments',
      () async {
    source.segments = [segment(1, 5)];
    await player.setSponsorBlock();
    await settings.saveSetting(
        SettingsValue(SponsorSegmentType.sponsor.settingsName(), 'false'));
    await settings.saveSetting(SettingsValue(
        SponsorSegmentType.musicOffTopic.settingsName(), 'false'));
    await player.setSponsorBlock();
    expect(source.requests, hasLength(1));
    expect(player.state.sponsorSegments, isEmpty);
  });

  test('optional SponsorBlock failure does not fail Music playback', () async {
    source.fails = true;
    await expectLater(player.setSponsorBlock(), completes);
    expect(player.state.currentlyPlaying, song);
    expect(player.state.isPlaying, isTrue);
    expect(player.state.sponsorSegments, isEmpty);
  });

  test('prepared initial skip is part of source setup and reused from cache',
      () async {
    app_main.isTv = true;
    player.audioSession = await AudioSession.instance;
    source.segments = [segment(0, 10)];
    final loaded = song.copyWith(formatStreams: [], adaptiveFormats: []);
    await player.playVideo([loaded], audio: true);

    expect(player.state.startAt, const Duration(seconds: 10));
    expect(player.state.position, const Duration(seconds: 10));
    expect((player.state.mediaCommand?.value as SwitchVideoValue).startAt,
        const Duration(seconds: 10));
    expect(source.requests, hasLength(1));
    await player.onProgress(player.state.startAt);
    final firstNotice = player.sponsorSkipNotice.value!;
    expect((firstNotice.startMs, firstNotice.endMs), (0, 10000));

    await player.playVideo([loaded], audio: true);
    expect(player.state.startAt, const Duration(seconds: 10));
    expect(source.requests, hasLength(1));
    await player.onProgress(player.state.startAt);
    final nextNotice = player.sponsorSkipNotice.value!;
    expect(player.playSponsorOnce(firstNotice), isFalse);
    expect(player.playSponsorOnce(nextNotice), isTrue);
    expect(player.state.position, Duration.zero);
  });

  test('replay suppression ends at another queue occurrence of the same song',
      () async {
    app_main.isTv = true;
    player.audioSession = await AudioSession.instance;
    source.segments = [segment(10, 20)];
    final loaded = song.copyWith(formatStreams: [], adaptiveFormats: []);
    for (final occurrence in ['first', 'second']) {
      await player
          .playVideo([loaded.copyWith(queueEntryId: occurrence)], audio: true);
      expect(player.state.currentQueueId, occurrence);
      expect(player.sponsorSkipNotice.value, isNull);
      await player.onProgress(const Duration(seconds: 11));
      expect(player.state.position, const Duration(seconds: 20));
      if (occurrence == 'first') {
        expect(player.playSponsorOnce(player.sponsorSkipNotice.value!), isTrue);
      }
    }
  });

  test(
      'late SponsorBlock does not delay the media switch or replace its source',
      () async {
    app_main.isTv = true;
    player.audioSession = await AudioSession.instance;
    source.pending = Completer<List<SponsorSegment>>();
    final switched = player.stream.firstWhere(
        (state) => state.mediaCommand?.type == MediaCommandType.switchVideo);
    final loading = player.playVideo(
        [song.copyWith(formatStreams: [], adaptiveFormats: [])],
        audio: true);
    final switchedState = await switched;
    expect(switchedState.startAt, Duration.zero);
    final initialCommand = switchedState.mediaCommand;
    source.pending!.complete([segment(0, 10)]);
    await loading;
    expect(identical(player.state.mediaCommand, initialCommand), isTrue);
    await player.onProgress(const Duration(seconds: 1));
    expect(player.state.mediaCommand?.type, MediaCommandType.seek);
    expect(player.state.mediaCommand?.value, const Duration(seconds: 10));
  });

  test('late lookup cannot overwrite a newer setting choice on the same song',
      () async {
    final pending = source.pending = Completer<List<SponsorSegment>>();
    final first = player.setSponsorBlock();
    await settings.saveSetting(
        SettingsValue(SponsorSegmentType.sponsor.settingsName(), 'false'));
    await settings.saveSetting(SettingsValue(
        SponsorSegmentType.musicOffTopic.settingsName(), 'false'));
    await player.setSponsorBlock();
    pending.complete([segment(1, 5)]);
    await first;
    expect(player.state.sponsorSegments, isEmpty);
  });

  test('late lookup cannot attach to another occurrence of the same song',
      () async {
    final pending = source.pending = Completer<List<SponsorSegment>>();
    final first = player.setSponsorBlock();
    player.seed(song.copyWith(queueEntryId: '${song.videoId}#2'));
    pending.complete([segment(1, 5)]);
    await first;
    expect(player.state.sponsorSegments, isEmpty);
  });

  test('ordinary video playback shares sponsor and non-music defaults',
      () async {
    player.seed(song.copyWith(musicMetadata: null));
    source.segments = [
      segment(1, 5),
      segment(10, 15, category: SponsorSegmentType.musicOffTopic),
    ];
    await player.setSponsorBlock();
    expect(source.requests.single.categories,
        [SponsorSegmentType.sponsor, SponsorSegmentType.musicOffTopic]);
    await player.onProgress(const Duration(seconds: 2));
    expect(player.state.position, const Duration(seconds: 5));
    await player.onProgress(const Duration(seconds: 11));
    expect(player.state.position, const Duration(seconds: 15));
  });

  test('downloaded Music skips cached segments without a network lookup',
      () async {
    player.seedOffline([
      segment(1.25, 5.75),
      segment(10, 15, category: SponsorSegmentType.musicOffTopic),
    ]);
    await player.setSponsorBlock();
    await player.onProgress(const Duration(seconds: 2));
    expect(player.state.position, const Duration(milliseconds: 5750));
    await player.onProgress(const Duration(seconds: 11));
    expect(player.state.position, const Duration(seconds: 15));
    expect(source.requests, isEmpty);

    await settings.saveSetting(SettingsValue(
        SponsorSegmentType.musicOffTopic.settingsName(), 'false'));
    await player.setSponsorBlock();
    await player.onProgress(const Duration(seconds: 2));
    expect(player.state.position, const Duration(milliseconds: 5750));
    await player.onProgress(const Duration(seconds: 11));
    expect(player.state.position, const Duration(seconds: 11));
    expect(source.requests, isEmpty);
  });

  test('old downloads without segment cache still play offline', () async {
    player.seedOffline([]);
    await player.setSponsorBlock();
    await player.onProgress(const Duration(seconds: 2));
    expect(player.state.position, const Duration(seconds: 2));
    expect(player.state.isPlaying, isTrue);
    expect(source.requests, isEmpty);
  });

  test('an edited download cannot apply original intervals a second time',
      () async {
    source.segments = [segment(1, 5)];
    await player.setSponsorBlock();
    await player.onProgress(const Duration(seconds: 2));
    final onlineNotice = player.sponsorSkipNotice.value!;
    source.requests.clear();
    player.seedOffline([segment(1, 5)], editSignature: 'edited');
    await player.setSponsorBlock();
    await player.onProgress(const Duration(seconds: 2));
    expect(player.state.hasEditedDownloadTimeline, isTrue);
    expect(player.state.sponsorSegments, isEmpty);
    expect(player.state.position, const Duration(seconds: 2));
    expect(player.sponsorSkipNotice.value, isNull);
    expect(player.playSponsorOnce(onlineNotice), isFalse);
    expect(source.requests, isEmpty);
  });
}
