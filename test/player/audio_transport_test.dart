import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart'
    show AudioProcessingState, PlaybackState;
import 'package:audio_session/audio_session.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/media_handler.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/models/music_similar_radio_preferences.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/models/song_transition.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/invidious_music_catalog_service.dart';
import 'package:clipious/music/services/music_similarity_provider.dart';
import 'package:clipious/music/services/music_prefetch_network_policy.dart';
import 'package:clipious/music/services/music_queue_preparation.dart';
import 'package:clipious/music/services/music_song_radio.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/direct_http_client.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/player/audio_playback_sources.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/music_selection_feedback.dart';
import 'package:clipious/player/models/music_audio_quality.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/player/models/watch_audio_track.dart';
import 'package:clipious/player/states/audio_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/audio_player.dart' as view;
import 'package:clipious/player/views/components/player_controls.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart' hide PlayerState;
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

import '../support/media_companion_transport.dart';
import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';
import '../music/music_recommendation_playability_fixture.dart';

class _AudioWithoutAutostart extends AudioPlayerCubit {
  _AudioWithoutAutostart(super.initialState, super.player, super.settings);

  @override
  void onInit() {}
}

class _SessionPlayer extends PlayerCubit {
  _SessionPlayer(super.initialState, super.settings, {super.ownAudioDecoder})
      : super(
            musicPrefetchNetworkPolicy:
                ValueNotifier(MusicPrefetchAdmission.allowed));

  @override
  Future<void> onReady() async {}
}

class _RadioCatalog extends MusicCatalogService {
  final suggestions = <({
    Set<String> excluded,
    bool Function() current,
    void Function(List<Video>)? partial,
    Completer<List<Video>> result
  })>[];

  @override
  Future<List<Video>> findSimilarRadioSongs(Video anchor,
      {required Iterable<Video> known,
      required Set<String> excludeVideoIds,
      Set<String> hiddenArtists = const {},
      void Function(List<Video>)? onPartialResults,
      required bool Function() isCurrent}) {
    final result = Completer<List<Video>>();
    suggestions.add((
      excluded: Set.of(excludeVideoIds),
      current: isCurrent,
      partial: onPartialResults,
      result: result
    ));
    return result.future;
  }

  final requests = <({
    String seed,
    Completer<List<MusicTrack>> result,
    bool Function() isCurrent,
    HttpRequestCancellation? cancellation,
    void Function(List<MusicTrack>)? partial,
  })>[];
  void Function()? refuse;

  @override
  Future<List<MusicTrack>> getRelatedToSong(Video seed,
      {Set<String> excludeVideoIds = const {},
      required bool Function() isCurrent,
      bool includePlaybackWindow = false,
      void Function()? onInstanceFailure,
      void Function(List<MusicTrack>)? onPartialResults,
      void Function()? onProgress}) {
    final result = Completer<List<MusicTrack>>();
    refuse = onInstanceFailure;
    requests.add((
      seed: seed.videoId,
      result: result,
      isCurrent: isCurrent,
      cancellation: HttpRequestCancellation.current,
      partial: onPartialResults,
    ));
    return result.future;
  }
}

class _PlayableRadioTrack extends MusicTrack {
  final Video video;

  _PlayableRadioTrack(this.video)
      : super(
            videoId: video.videoId, title: video.videoId, artists: ['Artist']);

  @override
  Video toVideo() => video;
}

class _PendingSongDetails extends Service {
  final requested = Completer<void>();
  final response = Completer<Video>();
  VoidCallback? onRequested;
  Video? immediate;
  bool joined = false;
  bool racing = false;

  Future<Video> _load(VideoLoadObserver? observer) async {
    requested.complete();
    onRequested?.call();
    final finish = joined ? null : observer?.onFreshRequest?.call(racing);
    try {
      return immediate ?? await response.future;
    } finally {
      finish?.call();
    }
  }

  @override
  Future<Video> getMusicVideo(String videoId,
          {Server? serverOverride,
          void Function(BackendPlayback)? onBackendRequest,
          VideoLoadObserver? loadObserver}) =>
      _load(loadObserver);

  @override
  Future<Video> getActivityVideo(String videoId, ActivityInstanceRoute route,
          {void Function(BackendPlayback)? onBackendRequest,
          VideoLoadObserver? loadObserver}) =>
      _load(loadObserver);

  @override
  Future<List<SponsorSegment>> getSponsorSegments(
          String videoId, List<SponsorSegmentType> types) async =>
      [];
}

class _TransportPlatform extends JustAudioPlatform {
  final players = <String, _TransportPlayer>{};
  final loadGates = <String, Future<void>>{};
  Future<void>? initializationGate;
  VoidCallback? onInitialize;
  _TransportPlayer? get player => players.values.lastOrNull;

  Iterable<_TransportPlayer> loaded(String trackId) =>
      players.values.where((native) => native.loads.any((load) =>
          _uriSources(load.audioSourceMessage.toMap()).any((source) =>
              Uri.parse(source['uri'] as String).queryParameters['id'] ==
              trackId)));

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    onInitialize?.call();
    final gate = initializationGate;
    initializationGate = null;
    if (gate != null) await gate;
    final player =
        players[request.id] = _TransportPlayer(request.id, loadGates);
    if (Platform.isAndroid) {
      // Online Music on Android starts the prepared rendition through the
      // per-decoder channel instead of JustAudioPlatform.play.
      final channel =
          MethodChannel('com.ryanheise.just_audio.methods.${request.id}');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'playReady') throw MissingPluginException();
        final revision = (call.arguments as Map)['videreLoadRevision'];
        if (revision == null ||
            player.events.isClosed ||
            player.loads.isEmpty ||
            player.loads.last.toMap()['videreLoadRevision'] != revision) {
          return false;
        }
        await player.play(PlayRequest());
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    return player;
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
          DisposeAllPlayersRequest request) async =>
      DisposeAllPlayersResponse();

  @override
  Future<DisposePlayerResponse> disposePlayer(
      DisposePlayerRequest request) async {
    await players[request.id]?.events.close();
    return DisposePlayerResponse();
  }
}

class _TransportPlayer extends AudioPlayerPlatform {
  final events = StreamController<PlaybackEventMessage>.broadcast();
  final Map<String, Future<void>> loadGates;
  final loads = <LoadRequest>[];
  final startedTracks = <String>{};
  final seeks = <Duration?>[];
  final skipSilenceAtPlay = <bool>[];
  final speeds = <double>[];
  final pitches = <double>[];
  bool skipSilenceEnabled = false;
  bool rejectSkipSilence = false;
  int skipSilenceRejections = 0;
  int plays = 0;
  int pauses = 0;
  Completer<void> nextPlay = Completer<void>();
  final firstPause = Completer<void>();
  Completer<void>? nextSeek;
  String? _loadedTrack;
  bool _playing = false;
  var _processingState = ProcessingStateMessage.idle;
  var _position = Duration.zero;
  var _sampledAtMillis = 0;

  _TransportPlayer(super.id, this.loadGates);

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => events.stream;

  void report(ProcessingStateMessage state, Duration position) {
    _processingState = state;
    _position = position;
    events.add(PlaybackEventMessage(
      processingState: state,
      updateTime: DateTime.now(),
      updatePosition: position,
      bufferedPosition: const Duration(seconds: 30),
      duration: const Duration(seconds: 30),
      icyMetadata: null,
      currentIndex: 0,
      androidAudioSessionId: null,
    ));
  }

  Future<void> advanceNativePlayback(AudioPlayerCubit transport) async {
    expect(_playing, isTrue);
    expect(_processingState, ProcessingStateMessage.ready);
    final channel = MethodChannel('com.ryanheise.just_audio.methods.$id');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'getPlaybackProgress') throw MissingPluginException();
      return {
        'positionMillis': _position.inMilliseconds,
        'bufferedPositionMillis': 30000,
        'durationMillis': 30000,
        'sampledAtMillis': _sampledAtMillis,
        'sourceRevision': loads.length,
        'playWhenReady': _playing,
        'isPlaying':
            _playing && _processingState == ProcessingStateMessage.ready,
        'processingState': _processingState.index,
        'suppressionReason': 0,
        'seekPending': false,
        'hasError': false,
      };
    });
    try {
      await transport.checkForStalledPlayback();
      _position += const Duration(milliseconds: 500);
      _sampledAtMillis += 500;
      await transport.checkForStalledPlayback();
    } finally {
      messenger.setMockMethodCallHandler(channel, null);
    }
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    _playing = true;
    if (_loadedTrack case final id?) startedTracks.add(id);
    skipSilenceAtPlay.add(skipSilenceEnabled);
    plays++;
    if (!nextPlay.isCompleted) nextPlay.complete();
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    _playing = false;
    pauses++;
    if (!firstPause.isCompleted) firstPause.complete();
    return PauseResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    seeks.add(request.position);
    final seekNumber = seeks.length;
    final pending = nextSeek;
    nextSeek = null;
    if (pending != null) {
      await pending.future;
      // Android completes an aborted seek when a newer one supersedes it.
      if (seeks.length != seekNumber || events.isClosed) return SeekResponse();
    }
    report(ProcessingStateMessage.ready, request.position ?? Duration.zero);
    return SeekResponse();
  }

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    loads.add(request);
    final source = _uriSources(request.audioSourceMessage.toMap()).firstOrNull;
    final id =
        Uri.tryParse(source?['uri'] as String? ?? '')?.queryParameters['id'];
    _loadedTrack = id;
    final gate = loadGates[id];
    if (gate != null) await gate;
    _processingState = ProcessingStateMessage.ready;
    _position = Duration.zero;
    events.add(PlaybackEventMessage(
      processingState: ProcessingStateMessage.ready,
      updateTime: DateTime.now(),
      updatePosition: Duration.zero,
      bufferedPosition: Duration.zero,
      duration: const Duration(seconds: 30),
      icyMetadata: null,
      currentIndex: 0,
      androidAudioSessionId: null,
    ));
    return LoadResponse(duration: const Duration(seconds: 30));
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async =>
      SetVolumeResponse();
  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async {
    speeds.add(request.speed);
    return SetSpeedResponse();
  }

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async {
    pitches.add(request.pitch);
    return SetPitchResponse();
  }

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
      SetSkipSilenceRequest request) async {
    if (request.enabled && rejectSkipSilence) {
      skipSilenceRejections++;
      throw UnsupportedError('Silence skipping unavailable');
    }
    skipSilenceEnabled = request.enabled;
    return SetSkipSilenceResponse();
  }

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async =>
      SetLoopModeResponse();
  @override
  Future<SetShuffleModeResponse> setShuffleMode(
          SetShuffleModeRequest request) async =>
      SetShuffleModeResponse();
  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
          SetShuffleOrderRequest request) async =>
      SetShuffleOrderResponse();
  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
          SetAndroidAudioAttributesRequest request) async =>
      SetAndroidAudioAttributesResponse();
}

Iterable<Map<dynamic, dynamic>> _uriSources(Object? value) sync* {
  if (value is Map) {
    if (value['uri'] is String) yield value;
    for (final child in value.values) {
      yield* _uriSources(child);
    }
  } else if (value is Iterable) {
    for (final child in value) {
      yield* _uriSources(child);
    }
  }
}

Video _playableVideo(String id, Server server, {bool music = false}) => Video(
      videoId: id,
      title: id,
      author: 'Artist',
      musicMetadata: music ? MusicMetadata(title: id, artist: 'Artist') : null,
      lengthSeconds: 30,
      playbackConnection: BackendPlayback(server),
      playbackSourceId: Object(),
      formatStreams: const [],
      adaptiveFormats: [
        AdaptiveFormat.fromJson({
          'url': '${server.url}/videoplayback?id=$id',
          'itag': '140',
          'type': 'audio/mp4',
          'clen': '300000',
          'lmt': '1',
          'projectionType': 'RECTANGULAR',
        }),
      ],
    );

void _mockIdleMusicOutput(WidgetTester tester) {
  const channel = MethodChannel('videre/music_output');
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method != 'listen' && call.method != 'cancel') {
      throw MissingPluginException();
    }
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}

Future<void> _withRadioPlayer(
    WidgetTester tester,
    Future<void> Function(_SessionPlayer player, _TransportPlatform platform,
            MediaHandler handler, Server server)
        exercise,
    {Server server = const Server(url: 'https://instance.example')}) async {
  _mockIdleMusicOutput(tester);
  await tester.runAsync(() async {
    final originalPlatform = JustAudioPlatform.instance;
    final platform = _TransportPlatform();
    JustAudioPlatform.instance = platform;
    addTearDown(() => JustAudioPlatform.instance = originalPlatform);
    db = await SembastSqfDb.createInMemory();
    usePlayableMusicFixtures(db);
    addTearDown(db.close);
    await db.upsertServer(server);
    await db.useServer(server);
    await db.saveSetting(
        SettingsValue(SponsorSegmentType.sponsor.settingsName(), 'false'));
    final app = TestAppCubit(AppState(0, server, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    addTearDown(app.close);
    final settings = TestSettingsCubit(SettingsState.init(), app);
    addTearDown(settings.close);
    final player =
        _SessionPlayer(PlayerState.init(null), settings, ownAudioDecoder: true);
    player.audioSession = await AudioSession.instance;
    final handler = app_main.mediaHandler = MediaHandler(player);
    addTearDown(player.close);
    await exercise(player, platform, handler, server);
  });
}

Future<void> _waitForRadio(bool Function() ready, String reason,
    {Duration timeout = const Duration(seconds: 3)}) async {
  final deadline = Stopwatch()..start();
  while (!ready() && deadline.elapsed < timeout) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(ready(), isTrue, reason: reason);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final scenario in [
    'admitted',
    'cancelled',
    'active video service',
    'cancelled during grace',
    'immediate details',
    'joined details',
    'short browse race',
    'long browse race',
    'initialization races details',
    'failed initialization races details',
    'stalled initialization races details',
    'visible Discover',
    'deferred artwork',
    'tuning during Discover',
    'leave Discover',
  ]) {
    testWidgets('cold Music decoder while metadata is pending ($scenario)',
        (tester) async {
      final target = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final lifecycle = tester.binding.lifecycleState;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      if (lifecycle != null) {
        addTearDown(
            () => tester.binding.handleAppLifecycleStateChanged(lifecycle));
      }
      try {
        await _withRadioPlayer(tester,
            (player, platform, handler, server) async {
          final original = service;
          final api = _PendingSongDetails();
          service = api;
          addTearDown(() {
            service = original;
            api.httpClient.close();
          });
          final activeService = scenario == 'active video service';
          if (activeService) {
            handler.playbackState.add(PlaybackState(
                processingState: AudioProcessingState.ready, playing: true));
          }
          final artwork = scenario == 'deferred artwork';
          final admitted = _playableVideo('selected001', server, music: true)
              .copyWith(videoThumbnails: [
            if (artwork)
              ImageObject('high', '/vi/selected001/hqdefault.jpg', 480, 360),
          ]);
          final immediate = scenario == 'immediate details';
          final joined = api.joined = scenario == 'joined details';
          final shortRace = scenario == 'short browse race';
          final racing =
              api.racing = shortRace || scenario == 'long browse race';
          final earlyCancellation = scenario == 'cancelled during grace';
          final changeTuning = scenario == 'tuning during Discover';
          final loading = Completer<void>();
          if (changeTuning) {
            platform.loadGates['selected001'] = loading.future;
          }
          final admittedAtInitialization = <bool>[];
          platform.onInitialize =
              () => admittedAtInitialization.add(player.state.hasVideo);
          final discover = scenario.endsWith('Discover');
          final release = discover || activeService
              ? player.prepareDiscoveryPlayer()
              : null;
          if (activeService) expect(release, isNull);
          if (discover) {
            expect(release, isNotNull);
            expect(player.prepareDiscoveryPlayer(), isNull);
            await _waitForRadio(() => platform.player != null,
                'visible Discover initializes a silent, empty player');
            final empty = platform.player!;
            expect(empty.loads, isEmpty);
            expect(empty.plays, 0);
            expect(player.state.hasVideo, isFalse);
            expect(handler.playbackState.value.processingState,
                AudioProcessingState.idle);
            if (scenario == 'leave Discover') {
              release!();
              await _waitForRadio(() => empty.events.isClosed,
                  'leaving Discover releases the unused player');
              expect(empty.loads, isEmpty);
              expect(empty.plays, 0);
              return;
            }
          }
          if (immediate) api.immediate = admitted;
          if (earlyCancellation) {
            api.onRequested =
                () => scheduleMicrotask(player.cancelPendingMusicSelection);
          }
          final unresolved = admitted.copyWith(
              playbackConnection: null,
              playbackSourceId: null,
              formatStreams: null,
              adaptiveFormats: null);
          final selecting = player.selectMusicOccurrence(
              MusicSelectionOccurrence(
                  source: 'test',
                  id: 'selected001',
                  title: 'Selected song',
                  entry: discover ? unresolved : null),
              (current) =>
                  player.playMusicResultSong(unresolved, isCurrent: current));
          await _waitForRadio(() => api.requested.isCompleted,
              'an incomplete recording requests song metadata');
          release?.call(); // Leaving the grid cannot cancel a claimed player.
          if (immediate) {
            await _waitForRadio(() => platform.player?.plays == 1,
                'fast details reach ordinary playback');
            expect(admittedAtInitialization, [true]);
            return;
          }
          expect(player.state.hasVideo, isFalse);
          expect(player.runtimeAudioDecoder, isNull);
          if (joined || racing) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
            expect(platform.players, isEmpty);
            if (joined || shortRace) {
              api.response.complete(admitted);
              await _waitForRadio(() => platform.player?.plays == 1,
                  'completed details reach ordinary playback');
              expect(admittedAtInitialization, [true]);
              return;
            }
          }
          if (activeService || earlyCancellation) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
            expect(platform.players, isEmpty);
            player.cancelPendingMusicSelection();
            api.response.complete(admitted);
            await selecting;
            return;
          }
          if (scenario.endsWith('initialization races details')) {
            final initialization = Completer<void>();
            platform.initializationGate = initialization.future;
            final fails = scenario.startsWith('failed');
            try {
              await _waitForRadio(() => admittedAtInitialization.isNotEmpty,
                  'metadata is still pending when decoder setup begins');
              api.response.complete(admitted);
              await _waitForRadio(() => player.runtimeAudioDecoder != null,
                  'the selected song has claimed the in-flight decoder');
              expect(admittedAtInitialization, [false]);
              expect(platform.players, isEmpty);
              if (scenario.startsWith('stalled')) {
                await _waitForRadio(() => platform.player?.plays == 1,
                    'the admitted song starts while optional setup is stalled',
                    timeout: const Duration(seconds: 6));
                final playing = platform.player!;
                initialization.complete();
                await _waitForRadio(
                    () =>
                        platform.players.length == 2 &&
                        platform.player!.events.isClosed,
                    'the late empty decoder is released');
                expect(platform.player!.loads, isEmpty);
                expect(platform.player!.plays, 0);
                expect(playing.loads, hasLength(1));
                expect(playing.events.isClosed, isFalse);
                await selecting;
                return;
              }
              if (fails) {
                initialization.completeError(StateError('test initialization'));
              } else {
                initialization.complete();
              }
              await selecting;
              await _waitForRadio(() => platform.player?.plays == 1,
                  'the admitted song starts after decoder initialization');
              expect(admittedAtInitialization, [false, if (fails) true]);
              expect(platform.players, hasLength(1));
              expect(platform.player!.loads, hasLength(1));
            } finally {
              if (!initialization.isCompleted) initialization.complete();
            }
            return;
          }
          await _waitForRadio(() => platform.player != null,
              'native player initializes during the metadata request');
          final warmed = platform.player!;
          expect(warmed.loads, isEmpty);
          expect(warmed.plays, 0);
          expect(handler.playbackState.value.processingState,
              AudioProcessingState.idle);
          if (scenario == 'cancelled') player.cancelPendingMusicSelection();
          api.response.complete(admitted);

          if (changeTuning) {
            try {
              await _waitForRadio(() => warmed.loads.isNotEmpty,
                  'the selected recording is still opening');
              player.runtimeAudioDecoder!
                ..setSpeed(1.25)
                ..setPitchSemitones(2);
            } finally {
              loading.complete();
            }
          }

          if (scenario == 'cancelled') {
            await selecting;
            await _waitForRadio(() => warmed.events.isClosed,
                'a cancelled warm-up releases the native player');
            expect(warmed.loads, isEmpty);
            expect(warmed.plays, 0);
            expect(player.state.hasVideo, isFalse);
          } else {
            await _waitForRadio(() => warmed.plays == 1,
                'the original native player starts the admitted song');
            expect(platform.players.values, [warmed]);
            expect(warmed.loads, hasLength(1));
            if (artwork) {
              await selecting;
              final expected =
                  Uri.parse('${server.url}/vi/selected001/hqdefault.jpg');
              expect((await player.getMediaItem(0))?.artUri, expected);
              expect(handler.mediaItem.value?.id, admitted.videoId);
              expect(handler.mediaItem.value?.artUri, isNull);
              await warmed.advanceNativePlayback(player.runtimeAudioDecoder!);
              await _waitForRadio(
                  () => handler.mediaItem.value?.artUri == expected,
                  'the notification receives artwork after native progress');
            }
            if (discover) {
              // Empty Media3 players already use unit speed and pitch.
              expect(warmed.speeds, [if (changeTuning) 1.25]);
              expect(warmed.pitches, [if (changeTuning) greaterThan(1.0)]);
              expect(player.runtimeAudioDecoder!.audioPlayer!.speed,
                  changeTuning ? 1.25 : 1.0);
              expect(player.runtimeAudioDecoder!.audioPlayer!.pitch,
                  changeTuning ? greaterThan(1.0) : 1.0);
            }
          }
        });
      } finally {
        debugDefaultTargetPlatformOverride = target;
      }
    });
  }

  test(
      'audio companion approval applies only to the current account and preload',
      () async {
    mockMediaCompanionTransport();
    final originalTarget = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = originalTarget);
    db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    const server = Server(
        url: 'https://instance.example',
        id: 'listener',
        customHeaders: {'X-Private-Test': 'account-only'});
    await db.upsertServer(server);
    await db.useServer(server);
    final base = _playableVideo('scoped', server);
    final local = base.adaptiveFormats!.first;
    const direct = 'https://media.example/videoplayback?q=%2B&itag=140';
    final video = base.copyWith(
      playbackConnection: null,
      adaptiveFormats: [
        AdaptiveFormat.fromJson({...local.toJson(), 'url': direct}),
        local,
        AdaptiveFormat.fromJson(
            {...local.toJson(), 'url': 'https://unselected.example/audio'}),
      ],
    );
    Future<AudioPlaybackSources> resolve([Video? item]) async =>
        (await resolveAudioPlaybackSources(
            video: item ?? video,
            offlineVideo: null,
            sessionId: 'fixture',
            isCurrent: () => true,
            skipDownload: true))!;
    final before = await resolve();
    expect((before.sources.single as UriAudioSource).uri.toString(), local.url);
    await db.setMediaCompanionOrigin(server, 'https://media.example',
        enabled: true);
    final allowed = await resolve();
    final sources = allowed.sources.cast<UriAudioSource>();
    expect(sources.map((s) => s.uri.toString()),
        unorderedEquals([local.url, direct]));
    final foreign = sources.singleWhere((s) => s.uri.host == 'media.example');
    expect(foreign.headers, isNull);
    expect(foreign.mediaCompanions?['origin'], server.url);
    expect(foreign.mediaCompanions?['origins'], ['https://media.example']);
    expect(foreign.mediaCompanions?['gatewayContext'], isA<String>());
    expect((foreign as ProgressiveAudioSource).playbackCache?['origin'],
        server.url);
    final sameHost = sources.singleWhere((s) => s.uri.toString() == local.url);
    expect(sameHost.headers?['X-Private-Test'], 'account-only');

    final prepared = await resolve(video.copyWith(adaptiveFormats: [local]));
    expect(samePreparedAudioSource(prepared, before), isFalse);
    expect(samePreparedAudioSource(allowed, await resolve()), isTrue);
    await db.setMediaCompanionOrigin(server, 'https://media.example',
        enabled: false);
    final revoked = await resolve();
    expect((revoked.sources.single as UriAudioSource).mediaCompanions, isNull);
    expect(samePreparedAudioSource(prepared, revoked), isFalse);
  });

  test('progressive audio sends only its own cache entry, DASH keeps children',
      () async {
    db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    const instance = Server(url: 'https://instance.example');
    await db.upsertServer(instance);
    await db.useServer(instance);
    final server = await db.getCurrentlySelectedServer();
    final video = _playableVideo('song0000001', server, music: true);
    final first = video.adaptiveFormats!.single;
    final formats = [
      first,
      for (final path in ['second.webm', 'audio.mpd'])
        AdaptiveFormat.fromJson(
            {...first.toJson(), 'url': '${server.url}/$path'}),
    ];
    final plan = (await resolveAudioPlaybackSources(
        video: video.copyWith(adaptiveFormats: formats),
        offlineVideo: null,
        sessionId: 'plan',
        isCurrent: () => true,
        skipDownload: true))!;
    final progressive = plan.sources.whereType<ProgressiveAudioSource>();
    expect(progressive, hasLength(2));
    final dash = plan.sources.whereType<DashAudioSource>().single;
    final children = dash.playbackCache!['resources'] as List;
    expect(children, hasLength(3));
    for (final source in progressive) {
      final entries = source.playbackCache!['resources'] as List;
      expect(entries.single,
          children.singleWhere((entry) => entry['url'] == source.sourceUrl));
    }
  });

  test('alternate uploads open only progressive selected-instance audio',
      () async {
    mockMediaCompanionTransport();
    final platform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = platform);
    db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    const instance = Server(
        url: 'https://instance.example/invidious',
        customHeaders: {'X-Private-Test': 'account-only'});
    await db.upsertServer(instance);
    await db.useServer(instance);
    await db.setMediaCompanionOrigin(instance, 'https://media.example',
        enabled: true);
    final server = await db.getCurrentlySelectedServer();
    final original = _playableVideo('original001', server, music: true);
    final upload = _playableVideo('another0001', server, music: true);
    final format = upload.adaptiveFormats!.single.toJson();
    final blocked = [
      for (final url in [
        'https://media.example/videoplayback',
        'https://r1.googlevideo.com/videoplayback',
        'http://instance.example/invidious/videoplayback',
        'https://instance.example:444/videoplayback',
        '${server.url}/audio.m3u',
        '${server.url}/audio.m3u8',
      ])
        AdaptiveFormat.fromJson({...format, 'url': url}),
    ];
    Future<AudioPlaybackSources> prepare(List<AdaptiveFormat> audio,
            {String? combined, VoidCallback? onBlocked}) async =>
        (await resolveAudioPlaybackSources(
            video: MusicAlternateUpload(upload.copyWith(
              adaptiveFormats: audio,
              formatStreams: [
                if (combined != null)
                  FormatStream(combined, '18', 'video/mp4', 'medium', 'mp4',
                      'h264', '360p', '360p', '640x360')
              ],
            )).playbackFor(original),
            offlineVideo: null,
            sessionId: 'alternate-upload',
            isCurrent: () => true,
            onBlockedMediaOrigin: onBlocked))!;
    const signed = 'videoplayback?id=another0001&sig=a%2Bb%2Fc&n=1&n=2';
    final plan = await prepare([
      ...blocked,
      AdaptiveFormat.fromJson({...format, 'url': signed, 'type': 'Audio/mp4'}),
    ]);
    final source = plan.sources.single as ProgressiveAudioSource;
    expect(source.uri.toString(), '${server.url}/$signed');
    expect(source.headers?['X-Private-Test'], 'account-only');
    expect(source.mediaCompanions, isNull);
    expect(source.playbackCache?['contentId'], upload.videoId);
    expect(source.playbackCache?['musicOpening'], isA<Map>());
    expect(source.playbackCache?['adaptiveVod'], isFalse);
    expect(source.playbackCache?['musicSong'], isNull);
    final resources = source.playbackCache?['resources'] as List;
    final cached = resources.single;
    expect(cached['url'], source.uri.toString());
    expect(cached['persistent'], isTrue);
    final muxed = '${server.url}/muxed.mp4';
    final muxedOnly = await prepare([], combined: muxed);
    final fallback = muxedOnly.sources.single as ProgressiveAudioSource;
    expect(fallback.sourceUrl, muxed);
    expect(fallback.headers?['X-Private-Test'], 'account-only');
    expect(fallback.mediaCompanions, isNull);
    expect(fallback.playbackCache?['contentId'], upload.videoId);
    expect(fallback.playbackCache?['musicSong'], isNull);
    expect(
        (await prepare([], combined: 'https://media.example/muxed.mp4'))
            .sources,
        isEmpty);
    var refused = false;
    expect((await prepare(blocked, onBlocked: () => refused = true)).sources,
        isEmpty);
    expect(refused, isTrue);
  });

  group('ChocolateMoo Music manifest fallback admission', () {
    const server = Server(url: 'https://eu.yt.chocolatemoo53.com');
    const ordinary = Server(url: 'https://ordinary.example');
    const id = 'music000001';
    const hls =
        '${'https://eu.yt.chocolatemoo53.com'}/api/manifest/hls_variant/fixture';
    const dash =
        '${'https://eu.yt.chocolatemoo53.com'}/api/manifest/dash/id/$id';
    const english = AudioTrack(
        id: 'en.original', displayName: 'English', audioIsDefault: true);
    const french = AudioTrack(id: 'fr.dub', displayName: 'French');

    setUp(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      db = await SembastSqfDb.createInMemory();
      addTearDown(db.close);
      await db.upsertServer(server);
      await db.useServer(server);
    });

    AdaptiveFormat format(String url, String itag,
            {bool video = false,
            AudioTrack? track,
            String bitrate = '128000'}) =>
        AdaptiveFormat(
            '500-999',
            bitrate,
            '0-499',
            url,
            itag,
            video
                ? 'video/mp4; codecs="avc1.640028"'
                : 'audio/mp4; codecs="mp4a.40.2"',
            '1000000',
            '1',
            'RECTANGULAR',
            'mp4',
            null,
            null,
            null,
            size: video ? '1280x720' : null,
            audioTrack: track);

    Video entry(Server account,
            {String? hlsUrl = hls,
            String? dashUrl = dash,
            List<AdaptiveFormat>? formats,
            bool listed = true}) =>
        _playableVideo(id, account, music: true).copyWith(
            isListed: listed,
            adaptiveFormats: formats ??
                [
                  format('${account.url}/videoplayback?itag=140', '140'),
                  format('${account.url}/videoplayback?itag=136', '136',
                      video: true)
                ],
            hlsUrl: hlsUrl,
            dashUrl: dashUrl);

    Future<AudioPlaybackSources> resolve(Video video,
            {MusicStreamingQuality? quality,
            MusicAudioQuality? explicit,
            bool selectedOriginOnly = false}) async =>
        (await resolveAudioPlaybackSources(
            video: video,
            offlineVideo: null,
            sessionId: 'choco-music',
            isCurrent: () => true,
            skipDownload: true,
            streamingQualityOverride: quality,
            qualityPreference: explicit,
            selectedOriginOnly: selectedOriginOnly))!;

    test('safe indexed MPD and HLS enter Auto Music after one direct opening',
        () async {
      final song = entry(server);
      final plan = await resolve(song);
      expect(plan.sources, hasLength(3));
      expect(plan.sources[0], isA<ProgressiveAudioSource>());
      expect(plan.sources[1], isA<HlsAudioSource>());
      final indexed = plan.sources[2] as DashAudioSource;
      expect(indexed.sourceUrl, '$dash?local=true');
      expect(indexed.inlineDashManifest, contains('indexRange="500-999"'));
      expect(indexed.inlineDashManifest, contains('/videoplayback?itag=140'));
      expect(plan.watchManifestPreparations, isEmpty);
      final again = await resolve(song);
      expect(samePreparedAudioSource(plan, again, index: 2), isTrue);
      final replaced = song.copyWith(adaptiveFormats: [
        format('${server.url}/videoplayback?itag=140&fresh=1', '140'),
        format('${server.url}/videoplayback?itag=136', '136', video: true),
      ]);
      expect(samePreparedAudioSource(plan, await resolve(replaced), index: 2),
          isFalse);
    });

    test(
        'explicit and fixed quality, private entries and speculative openings keep direct plan',
        () async {
      final song = entry(server);
      final plan = await resolve(song);
      for (final quality in [
        MusicStreamingQuality.dataSaver,
        MusicStreamingQuality.highest
      ]) {
        expect((await resolve(song, quality: quality)).sources,
            everyElement(isA<ProgressiveAudioSource>()));
      }
      expect((await resolve(song, explicit: plan.qualities.single)).sources,
          everyElement(isA<ProgressiveAudioSource>()));
      expect((await resolve(song, selectedOriginOnly: true)).sources,
          everyElement(isA<ProgressiveAudioSource>()));
      expect((await resolve(entry(server, listed: false))).sources,
          everyElement(isA<ProgressiveAudioSource>()));
      await db.upsertServer(ordinary);
      await db.useServer(ordinary);
      expect(
          (await resolve(entry(ordinary,
                  hlsUrl: '${ordinary.url}/manifest.m3u8', dashUrl: null)))
              .sources,
          everyElement(isA<ProgressiveAudioSource>()));
    });

    test('published DASH and an unapproved HLS origin are never Music fallback',
        () async {
      final formats = [
        format('${server.url}/videoplayback?itag=140', '140', track: english),
        format('${server.url}/videoplayback?itag=141', '141', track: french),
        format('${server.url}/videoplayback?itag=136', '136', video: true),
      ];
      final rejected = await resolve(entry(server,
          hlsUrl: 'https://unapproved.example/index.m3u8', formats: formats));
      expect(rejected.sources.single, isA<ProgressiveAudioSource>());
      final fallback = await resolve(entry(server, formats: formats));
      expect(fallback.sources, hasLength(2));
      final hlsSource = fallback.sources.last as HlsAudioSource;
      expect(hlsSource.preferredAudioLanguage, 'en');
      expect(hlsSource.preferredAudioLabel, 'English');
    });
  });

  group('ordinary Watch audio renditions', () {
    const server = Server(url: 'https://instance.example');
    const english = AudioTrack(
        id: 'en.original', displayName: 'English', audioIsDefault: true);
    const french = AudioTrack(id: 'fr.dub', displayName: 'French');

    setUp(() async {
      db = await SembastSqfDb.createInMemory();
      addTearDown(db.close);
      await db.upsertServer(server);
      await db.useServer(server);
    });

    AdaptiveFormat audio(String path, String bitrate, [AudioTrack? track]) =>
        AdaptiveFormat(null, bitrate, null, '${server.url}/$path', '140',
            'audio/mp4', '10000', '1', 'RECTANGULAR', 'mp4', 'aac', null, null,
            audioTrack: track);

    FormatStream muxed(String path, [AudioTrack? track]) => FormatStream(
        '${server.url}/$path',
        '18',
        'video/mp4',
        'medium',
        null,
        null,
        null,
        null,
        null,
        audioTrack: track);

    Future<AudioPlaybackSources> resolve(List<AdaptiveFormat> audio,
            {List<FormatStream> video = const [],
            String? trackId,
            String? preferredLabel,
            String? progressiveUrl}) async =>
        (await resolveAudioPlaybackSources(
            video: _playableVideo('language001', server)
                .copyWith(adaptiveFormats: audio, formatStreams: video),
            offlineVideo: null,
            sessionId: 'watch-audio-test',
            isCurrent: () => true,
            watchAudio: (trackId: trackId, progressiveUrl: progressiveUrl),
            preferredWatchLabel: preferredLabel,
            skipDownload: true))!;

    Iterable<String> paths(AudioPlaybackSources plan) =>
        plan.sources.cast<UriAudioSource>().map((source) => source.uri.path);

    test('Watch audio accepts a case-insensitive MIME type', () async {
      final format = audio('mixed-case', '128000', english)
        ..type = ' Audio/MP4 ';
      final plan = await resolve([format]);
      expect(paths(plan), ['/mixed-case']);
      expect(plan.watchTrackIds.values, [english.id]);
    });

    test('Watch Listen opens the selected HLS manifest even with direct tracks',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final entry = _playableVideo('language001', server).copyWith(
          adaptiveFormats: [
            audio('default', '128000', english),
            audio('dub', '128000', french),
          ],
          dashUrl: '${server.url}/api/manifest/dash/id/language001',
          hlsUrl: '${server.url}/api/manifest/hls_playlist/language001');
      final plan = (await resolveAudioPlaybackSources(
          video: entry,
          offlineVideo: null,
          sessionId: 'active-watch-manifest',
          isCurrent: () => true,
          skipDownload: true,
          watchAudio: (
            trackId: french.id,
            progressiveUrl: null
          ),
          watchManifest: (
            url: '${entry.hlsUrl}?local=true',
            dash: false,
            inlineDashManifest: null,
            generated: false,
            language: 'fr',
            label: 'French',
            trackId: french.id,
          )))!;
      expect(plan.sources.first, isA<HlsAudioSource>());
      final hls = plan.sources.first as HlsAudioSource;
      expect(hls.sourceUrl, '${entry.hlsUrl}?local=true');
      expect(hls.preferredAudioLanguage, 'fr');
      expect(hls.preferredAudioLabel, 'French');
      expect(plan.watchTrackIds[hls], french.id);
      expect(paths(plan), [
        '/api/manifest/hls_playlist/language001',
        '/api/manifest/dash/id/language001',
        '/dub',
      ]);
    });

    test('a manifest-only saved-track miss retains a default fallback',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final entry = _playableVideo('language001', server)
          .copyWith(adaptiveFormats: [], hlsUrl: '${server.url}/manifest.m3u8');
      final plan = (await resolveAudioPlaybackSources(
          video: entry,
          offlineVideo: null,
          sessionId: 'manifest-choice',
          isCurrent: () => true,
          skipDownload: true,
          watchAudio: (trackId: french.id, progressiveUrl: null),
          preferredWatchLabel: french.displayName))!;
      final candidates = plan.sources.cast<HlsAudioSource>().toList();
      expect(candidates, hasLength(2));
      expect(candidates.first.preferredAudioLanguage, 'fr');
      expect(candidates.first.preferredAudioLabel, 'French');
      expect(plan.watchTrackIds[candidates.first], french.id);
      expect(candidates.last.preferredAudioLanguage, isNull);
      expect(candidates.last.preferredAudioLabel, isNull);
      expect(plan.watchTrackIds[candidates.last], isNull);
    });

    test(
        'active indexed DASH is carried to Watch audio without resolving again',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const mpd = '<MPD type="static"><Period/></MPD>';
      final entry = _playableVideo('language001', server).copyWith(
          dashUrl: '${server.url}/manifest.mpd',
          adaptiveFormats: [audio('default', '128000', english)]);
      final plan = (await resolveAudioPlaybackSources(
          video: entry,
          offlineVideo: null,
          sessionId: 'indexed-active',
          isCurrent: () => true,
          skipDownload: true,
          watchAudio: (
            trackId: english.id,
            progressiveUrl: null
          ),
          watchManifest: (
            url: '${entry.dashUrl}?local=true',
            dash: true,
            inlineDashManifest: mpd,
            generated: true,
            language: null,
            label: null,
            trackId: english.id,
          )))!;
      final active = plan.sources.first as DashAudioSource;
      expect(active.inlineDashManifest, mpd);
      expect(active.sourceUrl, '${entry.dashUrl}?local=true');
      expect(active.preferredAudioLanguage, isNull);
      expect(active.preferredAudioLabel, isNull);
      expect(plan.watchManifestPreparations[active], isNull);
    });

    test('manifest-only Watch audio signs DASH lazily and preserves the MPD',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const dash = 'https://instance.example/api/manifest/dash/id/language001';
      const signed = '$dash?local=true&check=a%2Fb';
      const mpd = '<MPD type="static"><Period/></MPD>';
      final previous = service;
      final requests = <String>[];
      final client = MockClient((request) async {
        requests.add(request.url.toString());
        if (request.url.path == '/watch') {
          return http.Response(
              '<video id="player"><source type="application/dash+xml" src="${signed.replaceAll('&', '&amp;')}"></video>',
              200,
              request: request);
        }
        if (request.url.queryParameters.containsKey('check')) {
          return http.Response(mpd, 200, request: request);
        }
        return http.Response('No check ID.', 400, request: request);
      });
      service = Service(httpClient: client);
      addTearDown(() {
        service = previous;
        client.close();
      });
      final entry = _playableVideo('language001', server)
          .copyWith(adaptiveFormats: [], dashUrl: dash);
      final plan = (await resolveAudioPlaybackSources(
          video: entry,
          offlineVideo: null,
          sessionId: 'manifest-only',
          isCurrent: () => true,
          skipDownload: true,
          watchAudio: (trackId: null, progressiveUrl: null)))!;
      expect(requests, isEmpty);
      final candidate = plan.sources.single as DashAudioSource;
      final resolved =
          await plan.watchManifestPreparations[candidate]!() as DashAudioSource;
      expect(resolved.sourceUrl, signed);
      expect(resolved.inlineDashManifest, mpd);
      expect(resolved.preferredAudioLanguage, isNull);
      expect(requests, [
        '$dash?local=true',
        startsWith('${server.url}/watch?'),
        signed,
      ]);
    });

    test('DASH authorization refusals stop manifest preparation', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final previous = service;
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        return http.Response('refused', 403, request: request);
      });
      service = Service(httpClient: client);
      addTearDown(() {
        service = previous;
        client.close();
      });
      final plan = (await resolveAudioPlaybackSources(
          video: _playableVideo('language001', server)
              .copyWith(dashUrl: '${server.url}/manifest.mpd'),
          offlineVideo: null,
          sessionId: 'manifest-refusal',
          isCurrent: () => true,
          skipDownload: true,
          watchAudio: (trackId: null, progressiveUrl: null)))!;
      expect(requests, isEmpty);
      final candidate = plan.sources.first as DashAudioSource;
      await expectLater(
          plan.watchManifestPreparations[candidate]!(),
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'status', 403)));
      expect(requests, hasLength(1));
    });

    test('default and explicit track decisions precede bitrate ranking',
        () async {
      final formats = [
        audio('french-high', '256000', french),
        audio('english-low', '64000', english),
        audio('english-high', '128000', english),
        audio('french-low', '96000', french),
        audio('untagged', '480000'),
        audio('blocked', '768000',
            const AudioTrack(id: 'blocked', displayName: 'Blocked'))
          ..url = 'https://unrelated.example/blocked',
      ];
      final primary =
          await resolve(formats, video: [muxed('english-video', english)]);
      expect(
          paths(primary), ['/english-high', '/english-low', '/english-video']);
      expect(primary.watchTrackIds.values, everyElement(english.id));
      expect(primary.watchTracks, [
        (id: english.id, label: 'English'),
        (id: french.id, label: 'French'),
      ]);

      final explicit = await resolve(formats,
          video: [muxed('english-video', english)], trackId: french.id);
      expect(paths(explicit), ['/french-high', '/french-low']);
      expect(explicit.watchTrackIds.values, everyElement(french.id));
      expect(explicit.watchTracks, primary.watchTracks);
    });

    test('a declared default beats the video rendition and a missing choice',
        () async {
      final active = muxed('active-video');
      final formats = [audio('default-audio', '64000', english)];
      for (final prior in [active, muxed('dub-video', french)]) {
        final plan = await resolve(formats,
            video: [prior, muxed('other-video')],
            progressiveUrl: prior.url,
            trackId: 'unavailable-id');
        expect(paths(plan), ['/default-audio']);
        expect(plan.watchTrackIds.values, [english.id]);
      }

      final noDefault = await resolve([],
          video: [active, muxed('other-video')], progressiveUrl: active.url);
      expect(paths(noDefault), ['/active-video']);
      expect(noDefault.watchTrackIds, isEmpty);

      // A stale URL is not admitted just because a previous decoder used it.
      final stale = await resolve(formats,
          video: [active], progressiveUrl: '${active.url}?old-signature');
      expect(paths(stale), ['/default-audio']);
      expect(stale.watchTrackIds.values, [english.id]);
    });

    test('a language-only preference requires an unambiguous variant',
        () async {
      final formats = [
        audio('default', '128000', english),
        audio('dub', '128000', french),
      ];
      expect(paths(await resolve(formats, trackId: 'fr')), ['/dub']);
      expect(
          paths(await resolve(formats,
              trackId: 'fr.4', preferredLabel: 'French')),
          ['/dub']);
      final described = audio(
          'described',
          '128000',
          const AudioTrack(
              id: 'fr.ad', displayName: 'French audio description'));
      expect(paths(await resolve([...formats, described], trackId: 'fr')),
          ['/default']);
      expect(paths(await resolve([...formats, described], trackId: 'fr.ad')),
          ['/described']);
      expect(
          paths(await resolve([...formats, described],
              trackId: 'fr.3', preferredLabel: 'French audio description')),
          ['/described']);
      expect(
          paths(await resolve(formats,
              trackId: 'fr.3', preferredLabel: 'French audio description')),
          ['/default']);
    });

    test('untagged original audio precedes muxed video and a labeled dub',
        () async {
      final formats = [
        audio('dub', '256000', french),
        audio('original', '128000'),
      ];
      final auto = await resolve(formats, video: [muxed('muxed')]);
      expect(paths(auto), ['/original', '/muxed']);
      final dubVideo = muxed('dub-video', french);
      final switched = await resolve(formats,
          video: [dubVideo], progressiveUrl: dubVideo.url);
      expect(paths(switched), ['/original']);
      final explicit =
          await resolve(formats, video: [muxed('muxed')], trackId: french.id);
      expect(paths(explicit), ['/dub']);
    });

    test('untagged muxed fallback wins over ambiguous dubbed groups', () async {
      const other = AudioTrack(id: 'de.dub', displayName: 'German');
      final formats = [
        audio('french', '256000', french),
        audio('german', '64000', other),
      ];
      final safe = await resolve(formats, video: [muxed('unlabeled')]);
      expect(paths(safe), ['/unlabeled']);
      expect(safe.watchTrackIds, isEmpty);

      for (final audio in [formats, formats.reversed.toList()]) {
        final bounded = await resolve(audio);
        expect(paths(bounded), ['/german']);
        expect(bounded.watchTrackIds.values, [other.id]);
      }
    });

    test('conflicting exact URL identities stay unlabeled', () async {
      final active = FormatStream.fromJson(muxed('same', english).toJson());
      expect(active.audioTrack?.id, english.id);
      final video = Video(videoId: 'language001', formatStreams: [active]);
      expect(watchAudioTrackIdForProgressiveUrl(video, server, active.url),
          english.id);

      final conflict = [active, muxed('same', french)];
      expect(
          watchAudioTrackIdForProgressiveUrl(
              video.copyWith(formatStreams: conflict), server, active.url),
          isNull);
      final plan =
          await resolve([], video: conflict, progressiveUrl: active.url);
      expect(paths(plan), ['/same']);
      expect(plan.watchTracks, isEmpty);
      expect(plan.watchTrackIds, isEmpty);
    });
  });

  for (final completed in [true, false]) {
    test(
        completed
            ? 'native completion followed by automatic pause replays from zero'
            : 'a paused final second resumes without rewinding', () async {
      final originalTarget = debugDefaultTargetPlatformOverride;
      final originalPlatform = JustAudioPlatform.instance;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final platform = _TransportPlatform();
      JustAudioPlatform.instance = platform;
      db = await SembastSqfDb.createInMemory();
      const server = Server(url: 'https://instance.example');
      await db.upsertServer(server);
      await db.useServer(server);
      final app = TestAppCubit(AppState(0, null, HomeLayout()));
      await app.initState();
      app.intentDataStreamSubscription =
          const Stream<void>.empty().listen((_) {});
      final settings = TestSettingsCubit(SettingsState.init(), app);
      await settings.setAutoplayQueue(false);
      final video = _playableVideo('replaymusic1', server);
      final player = TestPlayerCubit(
          PlayerState.init(null).copyWith(
              isAudio: true,
              isHidden: false,
              currentlyPlaying: video,
              videos: [video]),
          settings);
      final audio = _AudioWithoutAutostart(
          AudioPlayerState(video: video), player, settings);
      MediaCommand? lastCommand;
      final commands = player.stream.listen((state) {
        final command = state.mediaCommand;
        if (command != null && command != lastCommand) {
          lastCommand = command;
          audio.handleCommand(command);
        }
      });
      Future<void> flush() async {
        for (var i = 0; i < 16; i++) {
          await Future<void>.delayed(Duration.zero);
        }
      }

      try {
        await audio.playVideo(false, startAt: Duration.zero);
        await platform.player!.nextPlay.future
            .timeout(const Duration(seconds: 5));
        await flush();
        expect(platform.player!.plays, 1);
        platform.player!.report(
            completed
                ? ProcessingStateMessage.completed
                : ProcessingStateMessage.ready,
            Duration(milliseconds: completed ? 30000 : 29900));
        await flush();
        if (!completed) {
          player.pause();
        }
        await platform.player!.firstPause.future
            .timeout(const Duration(seconds: 5));
        await flush();
        expect(audio.audioPlayer!.playing, isFalse);
        expect(platform.player!.pauses, 1);
        expect(player.state.isPlaying, isFalse);
        platform.player!.seeks.clear();
        final previousPlays = platform.player!.plays;
        platform.player!.nextPlay = Completer<void>();
        player.play();
        await platform.player!.nextPlay.future
            .timeout(const Duration(seconds: 5));
        await flush();
        expect(platform.player!.seeks, completed ? [Duration.zero] : isEmpty);
        expect(platform.player!.plays, previousPlays + 1);
        expect(audio.audioPlayer!.processingState, ProcessingState.ready);
      } finally {
        await commands.cancel();
        await audio.close();
        await player.close();
        await settings.close();
        await app.close();
        await db.close();
        JustAudioPlatform.instance = originalPlatform;
        debugDefaultTargetPlatformOverride = originalTarget;
      }
    });
  }

  for (final repeat in [PlayerRepeat.repeatOne, PlayerRepeat.repeatAll]) {
    test('Music $repeat restarts the decoder once on focus gain after EOF',
        () async {
      final originalTarget = debugDefaultTargetPlatformOverride;
      final originalPlatform = JustAudioPlatform.instance;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final platform = _TransportPlatform();
      JustAudioPlatform.instance = platform;
      db = await SembastSqfDb.createInMemory();
      const server = Server(url: 'https://instance.example');
      await db.upsertServer(server);
      await db.useServer(server);
      await db.saveSetting(
          SettingsValue(SponsorSegmentType.sponsor.settingsName(), 'false'));
      final app = TestAppCubit(AppState(0, server, HomeLayout()));
      await app.initState();
      app.intentDataStreamSubscription =
          const Stream<void>.empty().listen((_) {});
      final settings = TestSettingsCubit(SettingsState.init(), app);
      await settings.setRepeatMode(repeat);
      final player = _SessionPlayer(PlayerState.init(null), settings);
      player.audioSession = await AudioSession.instance;
      app_main.mediaHandler = MediaHandler(player);
      final track = _playableVideo('repeatSong1', server, music: true);
      await player.playVideo([track], audio: true, fromMusic: true);
      final occurrence = player.state.currentQueueId;
      final audio = AudioPlayerCubit(
          AudioPlayerState(video: player.state.currentlyPlaying),
          player,
          settings);
      var previous = player.state.mediaCommand;
      final commands = player.stream.listen((state) {
        final command = state.mediaCommand;
        if (command == null || identical(command, previous)) return;
        previous = command;
        audio.handleCommand(command);
      });
      Iterable<_TransportPlayer> loaded() => platform.loaded(track.videoId);
      int playCount() => loaded().fold(0, (total, p) => total + p.plays);
      Future<void> until(bool Function() ready, String reason) async {
        final deadline = Stopwatch()..start();
        while (!ready() && deadline.elapsed < const Duration(seconds: 2)) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(ready(), isTrue, reason: reason);
      }

      void focus(bool begin) {
        final event =
            AudioInterruptionEvent(begin, AudioInterruptionType.pause);
        player.handleAudioInterruption(event);
        audio.handleAudioInterruption(event);
      }

      try {
        await until(() => playCount() == 1 && player.state.isPlaying,
            'The source must be playing before foreground focus changes.');
        final decoder = loaded().single;
        focus(true);
        // just_audio pauses its decoder on focus loss, before the queued EOF.
        await audio.audioPlayer!.pause();
        await until(() => !player.state.isPlaying,
            'The controller must observe the native pause before EOF.');
        decoder.report(
            ProcessingStateMessage.completed, const Duration(seconds: 30));
        await until(() => player.state.mediaEvent.state == MediaState.completed,
            'The focused-out decoder must still report its EOF.');
        expect(playCount(), 1);
        expect(decoder.seeks, isEmpty);
        expect(loaded().expand((p) => p.loads), hasLength(1));

        focus(false);
        focus(false);
        await until(() => playCount() == 2 && player.state.isPlaying,
            'Focus gain must start the repeat from its beginning.');
        await Future<void>.delayed(Duration.zero);
        expect(player.state.currentQueueId, occurrence);
        expect(player.state.playQueue, isEmpty);
        expect(playCount(), 2);
        if (repeat == PlayerRepeat.repeatOne) {
          expect(loaded().expand((p) => p.loads), hasLength(1));
          expect(decoder.seeks, [Duration.zero]);
        } else {
          final loads = loaded().expand((p) => p.loads).toList();
          expect(loads, hasLength(2));
          expect(loads.last.initialPosition ?? Duration.zero, Duration.zero);
        }
      } finally {
        await commands.cancel();
        await audio.close();
        await player.close();
        await settings.close();
        await app.close();
        await db.close();
        JustAudioPlatform.instance = originalPlatform;
        debugDefaultTargetPlatformOverride = originalTarget;
      }
    });
  }

  for (final repeat in [PlayerRepeat.noRepeat, PlayerRepeat.repeatOne]) {
    testWidgets('Music retains a backward seek across an old EOF ($repeat)',
        (tester) async {
      await _withRadioPlayer(tester, (player, platform, _, server) async {
        await player.settings.setRepeatMode(repeat);
        await player.settings.setAutoplayQueue(true);
        final first = _playableVideo('seekRace001', server, music: true);
        final second = first.copyWith(queueEntryId: 'seekRace001#2');
        await player.playVideo([first, second], audio: true, fromMusic: true);
        await _waitForRadio(() => player.state.isPlaying,
            'The foreground decoder must be playing.');
        final native =
            platform.loaded(first.videoId).singleWhere((p) => p.plays > 0);
        final audio = player.manualMusicPreparer as AudioPlayerCubit;
        final decoder = audio.audioPlayer!;
        const duration = Duration(seconds: 30);
        const target = Duration(seconds: 5);
        native.report(
            ProcessingStateMessage.ready, const Duration(milliseconds: 29800));
        final held = native.nextSeek = Completer<void>();
        final completions = <String?>[];
        final subscription = player.stream.listen((state) {
          if (state.mediaEvent.state == MediaState.completed) {
            completions.add(state.currentQueueId);
          }
        });
        try {
          player.seek(target);
          await _waitForRadio(() => native.seeks.contains(target),
              'The user seek must be in flight.');
          final eof = decoder.processingStateStream
              .firstWhere((state) => state == ProcessingState.completed);
          native.report(ProcessingStateMessage.completed, duration);
          await eof.timeout(const Duration(seconds: 3));
          await Future<void>.delayed(Duration.zero);
          expect(completions, isEmpty);
          expect(player.state.currentQueueId, first.videoId);
          expect(native.seeks, [target]);
          held.complete();
          await _waitForRadio(
              () => decoder.processingState == ProcessingState.ready,
              'The seek must settle before playback reaches the end again.');
          native.report(ProcessingStateMessage.completed, duration);
          await _waitForRadio(
              () => repeat == PlayerRepeat.repeatOne
                  ? native.seeks.lastOrNull == Duration.zero
                  : player.state.currentQueueId == second.queueEntryId,
              'The next genuine completion must follow the selected repeat mode.');
          if (repeat == PlayerRepeat.repeatOne) {
            expect(native.seeks, [target, Duration.zero]);
            expect(player.state.currentQueueId, first.videoId);
          }
        } finally {
          if (!held.isCompleted) held.complete();
          await subscription.cancel();
        }
      });
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  test('Music repeats a bounded passage before normal queue completion',
      () async {
    final originalTarget = debugDefaultTargetPlatformOverride;
    final originalPlatform = JustAudioPlatform.instance;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final platform = _TransportPlatform();
    JustAudioPlatform.instance = platform;
    addTearDown(() {
      JustAudioPlatform.instance = originalPlatform;
      debugDefaultTargetPlatformOverride = originalTarget;
    });
    db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    const server = Server(url: 'https://instance.example');
    await db.upsertServer(server);
    await db.useServer(server);
    await db.saveSetting(
        SettingsValue(SponsorSegmentType.sponsor.settingsName(), 'false'));
    final app = TestAppCubit(AppState(0, server, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    addTearDown(app.close);
    final settings = TestSettingsCubit(SettingsState.init(), app);
    addTearDown(settings.close);
    await settings.setRepeatMode(PlayerRepeat.repeatAll);
    await settings.setAutoplayQueue(true);
    final player = _SessionPlayer(PlayerState.init(null), settings);
    addTearDown(player.close);
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(player);
    final first = _playableVideo('loopSong001', server, music: true);
    final second = _playableVideo('loopSong002', server, music: true);
    final third = _playableVideo('loopSong003', server, music: true);
    await player
        .playVideo([first, second, third], audio: true, fromMusic: true);
    final occurrence = player.state.currentQueueId;
    final audio = AudioPlayerCubit(
        AudioPlayerState(video: player.state.currentlyPlaying),
        player,
        settings);
    addTearDown(audio.close);
    final completed = <String?>[];
    final decoderSeeks = <DecoderSeekEvent>{};
    var previous = player.state.mediaCommand;
    final commands = player.stream.listen((state) {
      if (state.mediaEvent case final DecoderSeekEvent seek) {
        decoderSeeks.add(seek);
      }
      if (state.mediaEvent.state == MediaState.completed) {
        completed.add(state.currentQueueId);
      }
      final command = state.mediaCommand;
      if (command == null || identical(command, previous)) return;
      previous = command;
      audio.handleCommand(command);
    });
    addTearDown(commands.cancel);

    Future<void> until(bool Function() ready, String reason) async {
      final deadline = Stopwatch()..start();
      while (!ready() && deadline.elapsed < const Duration(seconds: 3)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(ready(), isTrue, reason: reason);
    }

    await until(
        () =>
            player.musicAbRepeat.value != null &&
            audio.audioPlayer?.playing == true,
        'Music must have a seekable native source before marking.');
    var native = platform.loaded(first.videoId).single;

    Future<void> setPausedPosition(Duration position) async {
      native.report(ProcessingStateMessage.ready, position);
      await until(() => audio.audioPlayer?.position == position,
          'The paused decoder must receive the precise marker position.');
    }

    Future<void> pause() async {
      player.pause();
      await until(() => audio.audioPlayer?.playing == false,
          'Pause must reach the native decoder.');
    }

    const a = Duration(milliseconds: 4250);
    const b = Duration(milliseconds: 8125);
    const duration = Duration(seconds: 30);
    await pause();
    await setPausedPosition(const Duration(milliseconds: 29500));
    expect(player.musicAbRepeat.value!.mark(), isFalse);
    expect(player.musicAbRepeat.value!.start, isNull);
    await setPausedPosition(a);
    expect(player.musicAbRepeat.value!.mark(), isTrue);
    expect(player.musicAbRepeat.value!.start, a);
    await setPausedPosition(const Duration(milliseconds: 4750));
    expect(player.musicAbRepeat.value!.mark(), isFalse);
    expect(player.musicAbRepeat.value!.start, a);
    expect(player.musicAbRepeat.value!.end, isNull);
    await setPausedPosition(b);
    expect(player.musicAbRepeat.value!.mark(), isTrue);
    expect(player.musicAbRepeat.value!.end, b);
    await until(() => native.seeks.lastOrNull == a && decoderSeeks.isNotEmpty,
        'Setting B must return to A while leaving the decoder paused.');
    expect(decoderSeeks.single.value, a);
    expect(audio.audioPlayer?.playing, isFalse);

    final markerSeekCount = native.seeks.length;
    player.seek(a);
    await until(() => native.seeks.length > markerSeekCount,
        'An explicit seek to the inclusive A boundary must reach the decoder.');
    expect(native.seeks.last, a);
    expect(player.musicAbRepeat.value!.isActive, isTrue);
    player.play();
    await until(() => audio.audioPlayer?.playing == true,
        'Play must resume the decoder before checking the boundary.');
    for (var i = 0; i < 2; i++) {
      final seekCount = native.seeks.length;
      native.report(
          ProcessingStateMessage.ready, b + const Duration(milliseconds: 50));
      await until(
          () => native.seeks.length > seekCount && decoderSeeks.length >= i + 2,
          'Crossing B must seek to A and notify the paired video on each pass.');
      expect(native.seeks.skip(seekCount), [a]);
      expect(decoderSeeks.map((event) => event.value), List.filled(i + 2, a));
    }
    expect(player.state.currentQueueId, occurrence);
    expect(completed, isEmpty);

    await pause();
    expect(player.musicAbRepeat.value!.isActive, isTrue);
    player.seek(b);
    await until(() => native.seeks.lastOrNull == b,
        'An explicit seek to the exclusive B boundary must reach the decoder.');
    expect(player.musicAbRepeat.value!.start, isNull);

    await setPausedPosition(a);
    expect(player.musicAbRepeat.value!.mark(), isTrue);
    await setPausedPosition(duration);
    final beforeEndBoundedRewind = decoderSeeks.length;
    expect(player.musicAbRepeat.value!.mark(), isTrue);
    expect(player.musicAbRepeat.value!.end, duration);
    await until(() => decoderSeeks.length > beforeEndBoundedRewind,
        'The end-bounded passage must first rewind to A.');
    native.report(ProcessingStateMessage.completed, duration);
    await until(
        () => audio.audioPlayer?.processingState == ProcessingState.completed,
        'The decoder must report EOF while paused.');

    final pendingSeek = native.nextSeek = Completer<void>();
    addTearDown(() {
      if (!pendingSeek.isCompleted) pendingSeek.complete();
    });
    const inside = Duration(seconds: 5);
    final beforeSeek = native.seeks.length;
    player.seek(inside);
    await until(() => native.seeks.lastOrNull == inside,
        'Start the explicit seek away from EOF.');
    final beforePlay = native.plays;
    player.play();
    await until(() => native.plays > beforePlay,
        'Play must reach the decoder while the explicit seek is held.');
    expect(native.seeks.skip(beforeSeek), [inside]);
    expect(audio.audioPlayer?.processingState, ProcessingState.completed);
    expect(player.state.currentQueueId, occurrence);
    expect(completed, isEmpty);

    pendingSeek.complete();
    await until(
        () => audio.audioPlayer?.processingState == ProcessingState.ready,
        'Native readiness must follow the explicit seek.');
    final seekCount = native.seeks.length;
    native.report(ProcessingStateMessage.completed, duration);
    await until(() => native.seeks.length > seekCount,
        'Native EOF at B must wrap the passage before the queue advances.');
    expect(native.seeks.skip(seekCount), [a]);
    expect(player.state.currentQueueId, occurrence);
    expect(completed, isEmpty);

    player.musicAbRepeat.value!.clear();
    expect(player.musicAbRepeat.value!.start, isNull);
    await pause();
    await setPausedPosition(a);
    expect(player.musicAbRepeat.value!.mark(), isTrue);
    await setPausedPosition(b);
    final pendingRewind = native.nextSeek = Completer<void>();
    addTearDown(() {
      if (!pendingRewind.isCompleted) pendingRewind.complete();
    });
    final beforeClear = decoderSeeks.length;
    final beforeRewind = native.seeks.length;
    expect(player.musicAbRepeat.value!.mark(), isTrue);
    await until(() => native.seeks.length > beforeRewind,
        'Setting B must start a native seek to A.');
    player.musicAbRepeat.value!.clear();
    expect(player.musicAbRepeat.value!.mark(), isTrue,
        reason: 'A new selection may begin while the old seek finishes.');
    expect(player.musicAbRepeat.value!.start, a);
    pendingRewind.complete();
    await until(() => decoderSeeks.length > beforeClear,
        'Clearing markers must still report the rewind which already reached the decoder.');
    expect(decoderSeeks.last.value, a);
    expect(player.musicAbRepeat.value!.isActive, isFalse);
    expect(player.musicAbRepeat.value!.start, a);
    expect(player.state.position, a);
    expect(audio.audioPlayer?.playing, isFalse);

    await setPausedPosition(b);
    final superseded = native.nextSeek = Completer<void>();
    addTearDown(() {
      if (!superseded.isCompleted) superseded.complete();
    });
    final beforeSuperseded = decoderSeeks.length;
    final beforeNewRewind = native.seeks.length;
    expect(player.musicAbRepeat.value!.mark(), isTrue);
    await until(() => native.seeks.length > beforeNewRewind,
        'The new repeat must start a rewind.');
    player.seek(b);
    await until(() => native.seeks.length == beforeNewRewind + 2,
        'An explicit seek must supersede the pending rewind.');
    superseded.complete();
    await Future<void>.delayed(Duration.zero);
    expect(decoderSeeks, hasLength(beforeSuperseded));
    expect(audio.audioPlayer?.position, b);
    expect(player.state.position, b);
    expect(player.musicAbRepeat.value!.start, isNull);

    await setPausedPosition(a);
    expect(player.musicAbRepeat.value!.mark(), isTrue);
    player.play();
    await until(() => audio.audioPlayer?.playing == true,
        'An unfinished selection must allow ordinary playback.');
    native.report(ProcessingStateMessage.completed, duration);
    await until(
        () =>
            player.state.currentlyPlaying?.videoId == second.videoId &&
            player.musicAbRepeat.value?.generation ==
                player.backendPlaybackGeneration,
        'Normal EOF must advance the queue and reset an unfinished selection.');
    expect(completed, contains(occurrence));
    expect(player.musicAbRepeat.value!.start, isNull);

    native = platform.loaded(second.videoId).single;
    await pause();
    await setPausedPosition(a);
    expect(player.musicAbRepeat.value!.mark(), isTrue);
    await setPausedPosition(b);
    final switchingRewind = native.nextSeek = Completer<void>();
    addTearDown(() {
      if (!switchingRewind.isCompleted) switchingRewind.complete();
    });
    final beforeSwitchRewind = native.seeks.length;
    final beforeSwitch = decoderSeeks.length;
    expect(player.musicAbRepeat.value!.mark(), isTrue);
    final oldControls = player.musicAbRepeat.value!;
    expect(oldControls.isActive, isTrue);
    await until(() => native.seeks.length > beforeSwitchRewind,
        'Start the old track rewind before changing decoders.');

    player.playNext();
    await until(
        () =>
            player.state.currentlyPlaying?.videoId == third.videoId &&
            player.musicAbRepeat.value?.generation ==
                player.backendPlaybackGeneration,
        'An explicit track change must clear an active passage.');
    switchingRewind.complete();
    await Future<void>.delayed(Duration.zero);
    expect(decoderSeeks, hasLength(beforeSwitch));
    expect(player.musicAbRepeat.value!.start, isNull);
    expect(player.musicAbRepeat.value!.isActive, isFalse);
    expect(oldControls.mark(), isFalse);
  });

  test('Music preserves seeks and promotes buffered decoders with Skip silence',
      () async {
    final originalTarget = debugDefaultTargetPlatformOverride;
    final originalPlatform = JustAudioPlatform.instance;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final platform = _TransportPlatform();
    JustAudioPlatform.instance = platform;
    db = await SembastSqfDb.createInMemory();
    const server = Server(url: 'https://instance.example');
    await db.upsertServer(server);
    await db.useServer(server);
    await db.saveSetting(
        SettingsValue(SponsorSegmentType.sponsor.settingsName(), 'false'));
    final app = TestAppCubit(AppState(0, server, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    final settings = TestSettingsCubit(SettingsState.init(), app);
    final player = _SessionPlayer(PlayerState.init(null), settings);
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(player);
    final tracks = [
      for (final id in ['beforeSong1', 'middleSong2', 'afterSong03'])
        _playableVideo(id, server, music: true),
    ];
    // Mount the same shared audio transport that receives the player's queue
    // commands on the device. Only the native decoder/clock are simulated.
    AudioPlayerCubit? audio;
    MediaCommand? lastCommand;
    final commands = player.stream.listen((state) {
      final command = state.mediaCommand;
      if (command != null && command != lastCommand) {
        lastCommand = command;
        audio?.handleCommand(command);
      }
    });
    final loaded = platform.loaded;
    Future<void> until(bool Function() ready, String reason) async {
      final deadline = Stopwatch()..start();
      while (!ready() && deadline.elapsed < const Duration(seconds: 3)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(ready(), isTrue, reason: reason);
    }

    try {
      await player.playVideo(tracks, audio: true, startIndex: 1);
      audio = AudioPlayerCubit(
          AudioPlayerState(video: player.state.currentlyPlaying),
          player,
          settings);
      await until(() => loaded(tracks[1].videoId).any((p) => p.plays > 0),
          'The middle song should start normally.');
      await loaded(tracks[1].videoId).single.advanceNativePlayback(audio);
      await until(
          () =>
              loaded(tracks.first.videoId).isNotEmpty &&
              loaded(tracks.last.videoId).isNotEmpty,
          'Both neighbors should be buffered before any skip.');
      final previous = loaded(tracks.first.videoId).single;
      final next = loaded(tracks.last.videoId).single;
      expect([previous.plays, next.plays], [0, 0]);
      final middle = loaded(tracks[1].videoId).single;
      expect(middle.skipSilenceAtPlay, [false]);

      await settings.setMusicSkipSilence(true);
      await until(() => middle.skipSilenceEnabled,
          'Opting in should update the active decoder.');
      expect([previous.skipSilenceEnabled, next.skipSilenceEnabled],
          [false, false]);
      const sourceTime = Duration(seconds: 12);
      audio.seek(sourceTime);
      await until(() => middle.seeks.contains(sourceTime),
          'A seek must use the unmodified source timestamp.');

      await settings.setSongTransitionMode(SongTransitionMode.fade);
      await until(() => !middle.skipSilenceEnabled,
          'Fade must keep the original source clock.');
      await settings.setSongTransitionMode(SongTransitionMode.pause);
      await until(() => middle.skipSilenceEnabled,
          'A pause starts at EOF and can use silence skipping.');
      await settings.setSongTransitionMode(SongTransitionMode.crossfade);
      await until(() => !middle.skipSilenceEnabled,
          'Crossfade must keep both decoders on their original clocks.');
      await settings.setSongTransitionMode(SongTransitionMode.seamless);

      player.playPrevious();
      await until(() => previous.plays > 0,
          'Swiping back should use the prepared player.');
      expect(player.state.currentlyPlaying?.videoId, tracks.first.videoId);
      expect(previous.loads, hasLength(1));
      expect(previous.skipSilenceAtPlay, [true]);

      await previous.advanceNativePlayback(audio);
      await until(
          () =>
              loaded(tracks[1].videoId)
                  .any((p) => !p.events.isClosed && p.plays == 0) ||
              loaded(tracks[1].videoId)
                  .any((p) => !p.events.isClosed && p.pauses > 0),
          'The next song should be ready before completion.');
      final bufferedMiddle =
          loaded(tracks[1].videoId).where((p) => !p.events.isClosed).last;
      final playsBeforeEnd = bufferedMiddle.plays;
      final loadsBeforeEnd = bufferedMiddle.loads.length;
      bufferedMiddle.rejectSkipSilence = true;
      previous.report(
          ProcessingStateMessage.completed, const Duration(seconds: 30));
      await until(() => bufferedMiddle.plays > playsBeforeEnd,
          'The real native completion event should reuse the prepared next player.');
      expect(player.state.currentlyPlaying?.videoId, tracks[1].videoId);
      expect(bufferedMiddle.loads, hasLength(loadsBeforeEnd));
      expect(bufferedMiddle.skipSilenceRejections, 1);
      expect(bufferedMiddle.skipSilenceAtPlay.last, isFalse);
      expect(audio.state.error, isNull);
    } finally {
      await commands.cancel();
      await audio?.close();
      await player.close();
      await settings.close();
      await app.close();
      await db.close();
      JustAudioPlatform.instance = originalPlatform;
      debugDefaultTargetPlatformOverride = originalTarget;
    }
  });

  testWidgets('mounted Music rolls its preparation window with the screen off',
      (tester) async {
    _mockIdleMusicOutput(tester);
    await tester.runAsync(() async {
      final originalPlatform = JustAudioPlatform.instance;
      final originalTarget = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final platform = _TransportPlatform();
      JustAudioPlatform.instance = platform;
      db = await SembastSqfDb.createInMemory();
      const server = Server(url: 'https://instance.example');
      await db.upsertServer(server);
      await db.useServer(server);
      await db.saveSetting(
          SettingsValue(SponsorSegmentType.sponsor.settingsName(), 'false'));
      final app = TestAppCubit(AppState(0, server, HomeLayout()));
      await app.initState();
      app.intentDataStreamSubscription =
          const Stream<void>.empty().listen((_) {});
      final settings = TestSettingsCubit(SettingsState.init(), app);
      final player = _SessionPlayer(PlayerState.init(null), settings);
      player.audioSession = await AudioSession.instance;
      final handler = app_main.mediaHandler = MediaHandler(player);
      final tracks = [
        for (var i = 1; i <= 5; i++)
          _playableVideo('locked-song-$i', server, music: true)
      ];
      const channel = MethodChannel('videre/proxy');
      final messenger = tester.binding.defaultBinaryMessenger;
      final cached = {tracks[2].videoId};
      final networkReads = <String>[];
      final fourthStarted = Completer<void>();
      final fifthStarted = Completer<void>();
      final releaseFourth = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'musicOpening':
            final id = call.arguments['contentId'] as String;
            return cached.contains(id) ? 'buffered' : 'missing';
          case 'warmMusicOpening':
            final id = call.arguments['playbackCache']['contentId'] as String;
            if (cached.contains(id)) return 'buffered';
            if (call.arguments['cacheOnly'] == true) return 'missing';
            expect(Uri.parse(call.arguments['uri'] as String).origin,
                Uri.parse(server.url).origin);
            networkReads.add(id);
            if (id == tracks[3].videoId && !fourthStarted.isCompleted) {
              fourthStarted.complete();
              await releaseFourth.future;
            }
            if (id == tracks[4].videoId && !fifthStarted.isCompleted) {
              fifthStarted.complete();
            }
            cached.add(id);
            return 'buffered';
          case 'cachedMusicSongs':
            return [];
          case 'cancelMusicOpening':
            return null;
          case 'playbackCacheStatus':
            return {'enabled': true, 'supported': true};
          default:
            throw MissingPluginException();
        }
      });

      _TransportPlayer? playing(Video track) => platform
          .loaded(track.videoId)
          .where((p) => !p.events.isClosed && p.plays > 0)
          .lastOrNull;

      Future<_TransportPlayer> waitFor(Video track) async {
        final clock = Stopwatch()..start();
        while (clock.elapsed < const Duration(seconds: 3)) {
          final decoder = playing(track);
          if (decoder != null &&
              player.state.currentQueueId == track.videoId &&
              handler.mediaItem.value?.id == track.videoId) {
            return decoder;
          }
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        throw StateError(
            'Music session or native decoder did not reach ${track.videoId}: '
            'queue=${player.state.currentQueueId}, notification=${handler.mediaItem.value?.id}, '
            'playing=${playing(track) != null}.');
      }

      WidgetsBinding.instance.addObserver(player);
      AudioPlayerCubit? mountedTransport;
      StreamSubscription<PlaybackState>? mediaStates;
      try {
        app_main.darkColorScheme = ThemeData.dark().colorScheme;
        await player.playVideo(tracks, audio: true);
        await tester.pumpWidget(MultiBlocProvider(
            providers: [
              BlocProvider<AppCubit>.value(value: app),
              BlocProvider<SettingsCubit>.value(value: settings),
              BlocProvider<PlayerCubit>.value(value: player),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                  body: view.AudioPlayer(
                      video: player.state.currentlyPlaying, miniPlayer: false)),
            )));
        mountedTransport = tester
            .element(find.byType(PlayerControls))
            .read<AudioPlayerCubit>();
        var decoder = await waitFor(tracks.first);
        final reported = <PlaybackState>[];
        mediaStates = handler.playbackState.listen(reported.add);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        var rendered = false;
        tester.binding.addPostFrameCallback((_) => rendered = true);
        expect(tester.binding.framesEnabled, isFalse);
        await decoder.advanceNativePlayback(mountedTransport);
        await fourthStarted.future.timeout(const Duration(seconds: 5));
        final openingStatuses = player.musicQueuePreparationStatuses.value;
        expect(
            openingStatuses.keys, tracks.skip(1).take(3).map((s) => s.videoId));
        expect(openingStatuses[tracks[2].videoId],
            MusicPreparationStatus.buffered);
        expect(networkReads, [tracks[3].videoId]);
        final nextStandby = platform.loaded(tracks[1].videoId).single;
        for (final distant in tracks.skip(2)) {
          expect(platform.loaded(distant.videoId), isEmpty);
        }
        for (var i = 1; i < tracks.length; i++) {
          if (i == 3) {
            await handler.skipToNext();
          } else {
            decoder.report(
                ProcessingStateMessage.completed, const Duration(seconds: 30));
          }
          decoder = await waitFor(tracks[i]);
          if (i == 1) {
            // Current playback can promote its neighbor while a farther
            // native request has yet to return, without another frame.
            expect(
                player.state.playQueue, tracks.skip(2).map((s) => s.videoId));
            expect(decoder, same(nextStandby));
            expect(decoder.loads, hasLength(1));
            await decoder.advanceNativePlayback(mountedTransport);
            releaseFourth.complete();
            await fifthStarted.future.timeout(const Duration(seconds: 5));
            expect(platform.loaded(tracks[4].videoId), isEmpty);
          }
          expect(handler.playbackState.value.playing, isTrue);
          expect(rendered, isFalse);
        }
        expect(reported, isNotEmpty);
        expect(reported.map((state) => state.playing), everyElement(isTrue));
      } finally {
        if (!releaseFourth.isCompleted) releaseFourth.complete();
        await mediaStates?.cancel();
        WidgetsBinding.instance.removeObserver(player);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final closed = mountedTransport?.stream.drain<void>();
        await tester.pumpWidget(const SizedBox.shrink());
        await closed;
        await player.close();
        await settings.close();
        await app.close();
        await db.close();
        messenger.setMockMethodCallHandler(channel, null);
        JustAudioPlatform.instance = originalPlatform;
        debugDefaultTargetPlatformOverride = originalTarget;
      }
    });
  });

  testWidgets('Listen advances through several tracks after locking at EOF',
      (tester) async {
    await _withRadioPlayer(tester, (player, platform, handler, server) async {
      final tracks = [
        for (var index = 1; index <= 5; index++)
          _playableVideo('viewListen$index', server),
      ];
      final first = tracks.first;
      final next = tracks[1];
      final releaseLoad = Completer<void>();
      platform.loadGates[next.videoId] = releaseLoad.future;
      await player.settings.setSongTransitionMode(SongTransitionMode.pause);
      await player.settings.setSongTransitionSeconds(10);
      await player.playVideo(tracks, audio: true);
      await _waitForRadio(
          () =>
              platform
                  .loaded(first.videoId)
                  .any((decoder) => decoder.plays > 0) &&
              handler.playbackState.value.playing,
          'The first Watch video must be playing in Listen mode.');
      expect(player.isMusicAudio, isFalse);
      final states = <PlaybackState>[];
      final subscription = handler.playbackState.listen(states.add);
      tester.binding.addObserver(player);
      try {
        expect(tester.binding.framesEnabled, isTrue);
        platform.loaded(first.videoId).single.report(
            ProcessingStateMessage.completed, const Duration(seconds: 30));
        await _waitForRadio(() => platform.loaded(next.videoId).isNotEmpty,
            'The second source must be opening before the screen locks.');
        expect(platform.loaded(next.videoId).last.startedTracks,
            isNot(contains(next.videoId)));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        expect(tester.binding.framesEnabled, isFalse);
        releaseLoad.complete();

        for (var index = 1; index < tracks.length; index++) {
          final track = tracks[index];
          await _waitForRadio(
              () =>
                  player.state.currentQueueId == track.videoId &&
                  platform.loaded(track.videoId).any(
                      (native) => native.startedTracks.contains(track.videoId)),
              '${track.videoId} must start while frame delivery is paused.');
          expect(tester.binding.framesEnabled, isFalse);
          if (index < tracks.length - 1) {
            platform.loaded(track.videoId).last.report(
                ProcessingStateMessage.completed, const Duration(seconds: 30));
          }
        }
        expect(states, isNotEmpty);
        expect(states.map((state) => state.playing), everyElement(isTrue),
            reason:
                'A paused media session drops Android foreground status and '
                'its CPU wake lock before the next source can play.');
      } finally {
        if (!releaseLoad.isCompleted) releaseLoad.complete();
        await subscription.cancel();
        tester.binding.removeObserver(player);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      }
    });
  });

  testWidgets(
      'Android transport starts without frames and survives UI attachment',
      (tester) async {
    _mockIdleMusicOutput(tester);
    await tester.runAsync(() async {
      final originalPlatform = JustAudioPlatform.instance;
      final originalTarget = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final platform = _TransportPlatform();
      JustAudioPlatform.instance = platform;
      db = await SembastSqfDb.createInMemory();
      const server = Server(url: 'https://instance.example');
      await db.upsertServer(server);
      await db.useServer(server);
      await db.saveSetting(
          SettingsValue(SponsorSegmentType.sponsor.settingsName(), 'false'));
      final app = TestAppCubit(AppState(0, server, HomeLayout()));
      await app.initState();
      app.intentDataStreamSubscription =
          const Stream<void>.empty().listen((_) {});
      final settings = TestSettingsCubit(SettingsState.init(), app);
      final player = _SessionPlayer(PlayerState.init(null), settings,
          ownAudioDecoder: true);
      player.audioSession = await AudioSession.instance;
      final handler = app_main.mediaHandler = MediaHandler(player);
      final song = _playableVideo('engine-song', server, music: true);

      Future<void> waitFor(bool Function() ready) async {
        final deadline = Stopwatch()..start();
        while (!ready() && deadline.elapsed < const Duration(seconds: 3)) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(ready(), isTrue);
      }

      try {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        expect(tester.binding.framesEnabled, isFalse);
        const position = Duration(milliseconds: 7421);
        await player.playVideo([song], audio: true, startAt: position);
        await waitFor(
            () => platform.loaded(song.videoId).any((p) => p.plays > 0));
        final native = platform.loaded(song.videoId).single;
        expect(native.loads.single.initialPosition, position);
        final transport = player.runtimeAudioDecoder!;

        await handler.pause();
        await waitFor(() => native.pauses > 0);
        await handler.play();
        await waitFor(() => native.plays == 2);

        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        app_main.darkColorScheme = ThemeData.dark().colorScheme;
        Widget surface({bool decoderOnly = false}) => MultiBlocProvider(
              providers: [
                BlocProvider<AppCubit>.value(value: app),
                BlocProvider<SettingsCubit>.value(value: settings),
                BlocProvider<PlayerCubit>.value(value: player),
              ],
              child: MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Scaffold(
                    body: view.AudioPlayer(
                        video: player.state.currentlyPlaying,
                        miniPlayer: false,
                        decoderOnly: decoderOnly)),
              ),
            );
        await tester.pumpWidget(surface(decoderOnly: true));
        expect(
            find.byType(BlocBuilder<AudioPlayerCubit, AudioPlayerState>,
                skipOffstage: false),
            findsNothing);
        expect(player.runtimeAudioDecoder, same(transport));

        await tester.pumpWidget(surface());
        expect(
            tester
                .element(find.byType(PlayerControls))
                .read<AudioPlayerCubit>(),
            same(transport));
        expect(platform.loaded(song.videoId).single, same(native));

        await tester.pumpWidget(const SizedBox.shrink());
        expect(transport.isClosed, isFalse);
        expect(native.events.isClosed, isFalse);
      } finally {
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpWidget(const SizedBox.shrink());
        await player.close();
        await settings.close();
        await app.close();
        await db.close();
        JustAudioPlatform.instance = originalPlatform;
        debugDefaultTargetPlatformOverride = originalTarget;
      }
    });
  });

  for (final playing in [true, false]) {
    testWidgets(
        'Music radio keeps the ${playing ? 'playing' : 'paused'} native decoder',
        (tester) async {
      await _withRadioPlayer(tester, (player, platform, handler, server) async {
        final seed = _playableVideo('radioSeed01', server, music: true)
            .copyWith(queueEntryId: 'radioSeed01#2');
        final oldTail = _playableVideo('radioOld001', server, music: true);
        await player.playVideo([seed, oldTail], audio: true, fromMusic: true);
        await _waitForRadio(
            () =>
                platform
                    .loaded(seed.videoId)
                    .any((native) => native.plays == 1) &&
                player.state.isPlaying,
            'The original queue is playing.');
        final native = platform.loaded(seed.videoId).single;
        final decoder = player.runtimeAudioDecoder!.audioPlayer!;
        if (!playing) {
          await handler.pause();
          await _waitForRadio(
              () => native.pauses > 0 && !player.state.isPlaying,
              'The native decoder has paused.');
        }
        const midway = Duration(seconds: 12);
        player.seek(midway);
        await _waitForRadio(
            () =>
                native.seeks.lastOrNull == midway &&
                player.state.position >= midway &&
                decoder.position >= midway,
            'The seed has reached its seek position.');
        final mounted = player.state.currentlyPlaying;
        final command = player.state.mediaCommand;
        final generation = player.backendPlaybackGeneration;
        List<int> nativeCalls() => [
              native.loads.length,
              native.seeks.length,
              native.plays,
              native.pauses
            ];
        final callsBeforeRadio = nativeCalls();
        await _waitForRadio(
            () =>
                player.savedSession?.androidResumption?.occurrence ==
                seed.queueEntryId,
            'The active occurrence has a saved resume source.');
        final resumeSource = player.savedSession!.androidResumption!.toJson();

        final catalog = _RadioCatalog();
        final request = player.startCurrentMusicSongRadio(seed,
            queueTitle: 'Related radio', catalog: catalog);
        await _waitForRadio(() => catalog.requests.isNotEmpty,
            'Radio requests the first batch from the selected song.');
        expect(catalog.requests.single.seed, seed.videoId);
        expect(player.musicQueueTitle, 'Related radio');
        expect(player.state.playQueue, isEmpty);
        expect(player.state.videos.map((v) => v.videoId), [seed.videoId]);
        expect(await request.timeout(const Duration(seconds: 2)),
            MusicSongRadioResult.started);
        final next = ['radioNext01', 'radioNext02', 'radioNext03'];
        catalog.requests.single.result.complete([
          for (final id in next)
            _PlayableRadioTrack(_playableVideo(id, server, music: true)),
        ]);
        await _waitForRadio(() => player.state.playQueue.isNotEmpty,
            'The first batch appends behind the mounted seed.');
        expect(player.state.playQueue, next);
        expect(player.state.videos.map((video) => video.videoId),
            [seed.videoId, ...next]);
        await _waitForRadio(
            () => player.savedSession?.queueTitle == 'Related radio',
            'The radio queue has been saved.');
        expect(player.savedSession!.androidResumption?.toJson(), resumeSource);
        expect(player.state.currentQueueId, seed.queueEntryId);
        expect(player.state.currentlyPlaying, same(mounted));
        expect(player.state.mediaCommand, same(command));
        expect(player.backendPlaybackGeneration, generation);
        expect(player.runtimeAudioDecoder!.audioPlayer, same(decoder));
        expect(platform.loaded(seed.videoId).single, same(native));
        expect(native.events.isClosed, isFalse);
        expect(nativeCalls(), callsBeforeRadio);
        expect(player.state.isPlaying, playing);
        expect(decoder.playing, playing);
        expect(
            decoder.position, playing ? greaterThanOrEqualTo(midway) : midway);
      });
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets('Music radio ignores a pending batch after queue replacement',
      (tester) async {
    await _withRadioPlayer(tester, (player, platform, handler, server) async {
      final seed = _playableVideo('radioSeed01', server, music: true);
      final replacement = _playableVideo('replacement', server, music: true);
      final catalog = _RadioCatalog();
      await player.playMusicSongRadio(seed,
          queueTitle: 'Related radio', catalog: catalog);
      await _waitForRadio(() => catalog.requests.isNotEmpty,
          'The seed has an outstanding radio request.');
      await player.playVideo([replacement], audio: true, fromMusic: true);
      await _waitForRadio(
          () => player.state.currentQueueId == replacement.videoId,
          'The replacement queue owns the player.');
      expect(catalog.requests.single.isCurrent(), isFalse);
      expect(catalog.requests.single.cancellation?.isCancelled, isTrue);
      catalog.requests.single.result.complete([
        _PlayableRadioTrack(_playableVideo('radioNext01', server, music: true)),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(player.state.playQueue, isEmpty);
      expect(player.state.videos.map((v) => v.videoId), [replacement.videoId]);
      expect(catalog.requests, hasLength(1));
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  for (final mode in [
    'enabled',
    'disabled',
    'revoked',
    'private',
    'low queue'
  ]) {
    testWidgets('Music radio admits similar songs only after decoding ($mode)',
        (tester) async {
      await _withRadioPlayer(tester, (player, platform, handler, server) async {
        Video song(String id) =>
            _playableVideo(id, server, music: true).copyWith(isListed: true);
        final seed = mode == 'private'
            ? WatchVideoSelection.bind(song('radioSeed01'), server)
            : song('radioSeed01');
        final ordinary = [for (var i = 0; i < 6; i++) song('radioBase0$i')];
        final broken = song('radioBad001');
        final good = song('radioGood01');
        final next = song('radioGood02');
        final decoded = <String>[];
        final proof = Completer<bool>();
        MusicRecommendationPlayability.installForTesting(db,
            primary: server,
            respectStartupPriority: false,
            preflight: (_, __, current) async => current(),
            decodedPreflight: (candidate, destination, current) async {
              expect(destination.url, server.url);
              expect(candidate.hasOnlinePlaybackDetails, isTrue);
              decoded.add(candidate.videoId);
              if (candidate.videoId == broken.videoId) return false;
              if (candidate.videoId == good.videoId) {
                return await proof.future && current();
              }
              return current();
            });
        if (mode != 'disabled') {
          await MusicSimilarRadioPreferences.setEnabled(db, true);
        }
        final catalog = _RadioCatalog();
        await player.playMusicSongRadio(seed,
            queueTitle: 'Radio', catalog: catalog);
        await _waitForRadio(() => catalog.requests.isNotEmpty,
            'The ordinary radio is available.');
        catalog.requests.single.result
            .complete([for (final song in ordinary) _PlayableRadioTrack(song)]);
        if (mode == 'disabled' || mode == 'private') {
          await _waitForRadio(
              () => player.state.playQueue.length == ordinary.length,
              'All ordinary songs load.');
          expect(catalog.suggestions, isEmpty);
          expect(decoded, isEmpty);
          return;
        }
        await _waitForRadio(() => catalog.suggestions.isNotEmpty,
            'The opted-in station requests similar songs.');
        final lookup = catalog.suggestions.single;
        expect(
            lookup.excluded,
            containsAll(
                [seed.videoId, ...ordinary.map((song) => song.videoId)]));
        expect(player.state.playQueue,
            ordinary.take(3).map((song) => song.videoId));
        final alternate = MusicAlternateUpload(song('radioAux001'))
            .playbackFor(song('radioAlt001'));
        lookup.partial!([alternate, broken, broken, good]);
        await _waitForRadio(() => decoded.contains(good.videoId),
            'The exact audio is checked before insertion.');
        expect(decoded, [broken.videoId, good.videoId]);
        expect(player.state.playQueue, isNot(contains(good.videoId)));
        if (mode == 'revoked') {
          await MusicSimilarRadioPreferences.setEnabled(db, false);
          expect(lookup.current(), isFalse);
          await _waitForRadio(
              () => player.state.playQueue.length == ordinary.length,
              'Revoking releases the ordinary refill.');
          proof.complete(true);
          lookup.result.complete([good, next]);
          await Future<void>.delayed(Duration.zero);
          expect(player.state.playQueue, ordinary.map((song) => song.videoId));
          return;
        }
        if (mode == 'low queue') {
          for (final track in ordinary.take(2)) {
            player.removeVideoFromQueue(track.videoId);
          }
          await _waitForRadio(
              () => player.state.playQueue.contains(ordinary.last.videoId),
              'A low queue releases the ready songs before the optional decode.');
          expect(player.state.playQueue,
              ordinary.skip(2).map((song) => song.videoId));
          expect(lookup.current(), isTrue);
        }
        proof.complete(true);
        await _waitForRadio(() => player.state.playQueue.contains(good.videoId),
            'The verified suggestion is published while another is pending.');
        expect(lookup.result.isCompleted, isFalse);
        lookup.partial!([broken, good, next]);
        await _waitForRadio(() => player.state.playQueue.contains(next.videoId),
            'Decoded suggestions were interleaved.');
        lookup.result.complete([good, next]);
        expect(decoded, [broken.videoId, good.videoId, next.videoId]);
        if (mode == 'low queue') {
          expect(player.state.playQueue, [
            ...ordinary.skip(2).map((song) => song.videoId),
            good.videoId,
            next.videoId,
          ]);
          return;
        }
        expect(player.state.playQueue, [
          ...ordinary.take(3).map((song) => song.videoId),
          good.videoId,
          ...ordinary.skip(3).map((song) => song.videoId),
          next.videoId,
        ]);
        final admitted = player.state.videos
            .firstWhere((song) => song.videoId == good.videoId);
        expect(admitted.playbackConnection, same(good.playbackConnection));
        expect(admitted.adaptiveFormats, good.adaptiveFormats);
        expect(player.state.playQueue, isNot(contains(broken.videoId)));
        expect(player.state.playQueue, isNot(contains(alternate.videoId)));
        for (final track in ordinary.take(3)) {
          player.removeVideoFromQueue(track.videoId);
        }
        await _waitForRadio(
            () => platform.loaded(seed.videoId).any((p) => p.plays > 0),
            'The seed has a running decoder.');
        platform.loaded(seed.videoId).single.report(
            ProcessingStateMessage.completed, const Duration(seconds: 30));
        await _waitForRadio(
            () =>
                player.state.currentQueueId == good.videoId &&
                platform.loaded(good.videoId).any(
                    (native) => native.startedTracks.contains(good.videoId)),
            'At EOF the queue loads and starts the exact verified recording.');
      });
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets(
      'Music radio keeps the decoded rendition with custom backend retries',
      (tester) async {
    final origin = (await tester
        .runAsync(() => HttpServer.bind(InternetAddress.loopbackIPv4, 0)))!;
    addTearDown(() => origin.close(force: true));
    final server = Server(url: 'http://127.0.0.1:${origin.port}');
    const id = 'radioProof1';
    const title = 'New recording';
    const artist = 'New artist';
    final audio =
        File('test/fixtures/music_playability/tone.m4a').readAsBytesSync();
    final mediaReads = <String>[];
    const channel = MethodChannel('com.github.dvbeckwitt.videre/music_opening');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        channel,
        (call) async =>
            call.method == 'decode' &&
            listEquals(call.arguments as Uint8List, audio));
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await _withRadioPlayer(tester, (player, platform, handler, server) async {
      await HttpOverrides.runZoned(() async {
        origin.listen((request) async {
          final rendition = request.uri.queryParameters['rendition'];
          final body = rendition == 'good' ? audio : utf8.encode('invalid AAC');
          mediaReads.add('${request.uri.path}:$rendition');
          request.response
            ..statusCode = HttpStatus.partialContent
            ..headers.contentType = ContentType('audio', 'mp4')
            ..headers.set(HttpHeaders.contentRangeHeader,
                'bytes 0-${body.length - 1}/${body.length}')
            ..contentLength = body.length
            ..add(body);
          await request.response.close();
        });
        final apiReads = <String>[];
        final recording = {
          'type': 'video',
          'videoId': id,
          'title': title,
          'genre': 'Music',
          'author': '$artist - Topic',
          'authorId': 'UC0123456789012345678901',
          'lengthSeconds': 30,
          'isListed': true,
          'description':
              'Provided to YouTube by Distributor\n\n$title · $artist\n\nAlbum\n\n℗ 2026 Distributor\n\nAuto-generated by YouTube.',
          'adaptiveFormats': [
            for (final (rendition, bitrate) in [
              ('bad', 160000),
              ('good', 128000)
            ])
              {
                'url':
                    '${server.url}/videoplayback?id=$id&rendition=$rendition',
                'type': 'audio/mp4',
                'itag': '140',
                'bitrate': bitrate
              }
          ]
        };
        final previous = service;
        final api = service = Service(httpClient: MockClient((request) async {
          final path = request.url.path;
          apiReads.add(path);
          final data = path == '/api/v1/search' ? [recording] : recording;
          return http.Response.bytes(utf8.encode(jsonEncode(data)), 200,
              headers: {'content-type': 'application/json'}, request: request);
        }));
        addTearDown(() {
          service = previous;
          api.httpClient.close();
        });
        var providerReads = 0;
        final provider = MusicSimilarityProvider(
            lastFmKey: 'fixture',
            createClient: () => MockClient((_) async {
                  providerReads++;
                  return http.Response(
                      jsonEncode({
                        'similartracks': {
                          'track': [
                            {
                              'name': title,
                              'artist': {'name': artist}
                            }
                          ]
                        }
                      }),
                      200);
                }));
        final realCatalog =
            InvidiousMusicCatalogService(api: api, similarity: provider);
        await PlaybackInstanceFallback.saveBackendRetries(db, 0);
        await MusicSimilarRadioPreferences.setEnabled(db, true);
        final seed = _playableVideo('radioSeed01', server, music: true)
            .copyWith(
                title: 'Original recording',
                musicMetadata: const MusicMetadata(
                    title: 'Original recording', artist: 'Seed artist'),
                playbackConnection: BackendPlayback(server, backendRetries: 0),
                isListed: true);
        final catalog = _RadioCatalog();
        await player.playMusicSongRadio(seed,
            queueTitle: 'Radio', catalog: catalog);
        await _waitForRadio(
            () => catalog.requests.isNotEmpty, 'Ordinary songs requested.');
        await _waitForRadio(
            () => platform.loaded(seed.videoId).any((p) => p.plays > 0),
            'The seed decoder started.');
        await platform
            .loaded(seed.videoId)
            .single
            .advanceNativePlayback(player.runtimeAudioDecoder!);
        catalog.requests.first.result.complete([
          for (var i = 0; i < 4; i++)
            _PlayableRadioTrack(
                _playableVideo('radioBase0$i', server, music: true)),
        ]);
        await _waitForRadio(
            () => catalog.suggestions.isNotEmpty, 'Similar songs requested.');
        final lookup = catalog.suggestions.first;
        final matches = await realCatalog.findSimilarRadioSongs(
            seed.copyWith(playbackConnection: null),
            known: player.state.videos,
            excludeVideoIds: lookup.excluded,
            isCurrent: lookup.current);
        expect(matches.map((song) => song.videoId), [id],
            reason:
                'Similarity reads: $providerReads, catalog reads: $apiReads, media openings: $mediaReads');
        lookup.result.complete(matches);
        await _waitForRadio(() => player.state.playQueue.contains(id),
            'Decoded recording queued.');
        final admitted = player.state.videos.firstWhere((v) => v.videoId == id);
        final goodUrl = '${server.url}/videoplayback?id=$id&rendition=good';
        expect(admitted.formatStreams, isEmpty);
        expect(admitted.adaptiveFormats!.map((f) => f.url), [goodUrl]);
        expect(mediaReads, ['/videoplayback:bad', '/videoplayback:good']);
        await player.skipToVideo(player.state.videos.indexOf(admitted));
        await _waitForRadio(
            () => platform.loaded(id).any((p) => p.startedTracks.contains(id)),
            'Selected radio recording started.');
        final actual = platform
            .loaded(id)
            .expand((p) => p.loads)
            .expand((load) => _uriSources(load.audioSourceMessage.toMap()))
            .map((s) => s['uri'])
            .whereType<String>()
            .where((url) => Uri.parse(url).queryParameters['id'] == id);
        expect(actual.toSet(), {goodUrl});
        expect(apiReads.where((path) => path == '/api/v1/videos/$id'),
            hasLength(1));
      }, createHttpClient: (_) => createDirectHttpClient());
    }, server: server);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
      'Music radio advances a cold seed at EOF and refills the edited queue',
      (tester) async {
    await _withRadioPlayer(tester, (player, platform, handler, server) async {
      Video song(String id) => _playableVideo(id, server, music: true);
      final seed = song('radioSeed01');
      final catalog = _RadioCatalog();
      final start = player.playMusicSongRadio(seed,
          queueTitle: 'Related radio', catalog: catalog);
      await _waitForRadio(
          () =>
              catalog.requests.isNotEmpty &&
              platform.loaded(seed.videoId).any((p) => p.plays == 1) &&
              player.state.isPlaying,
          'The selected seed plays before its related lookup completes.');
      await start.timeout(const Duration(seconds: 2));
      expect(player.state.playQueue, isEmpty);
      final seedNative = platform.loaded(seed.videoId).single;
      seedNative.report(
          ProcessingStateMessage.completed, const Duration(seconds: 30));
      await _waitForRadio(() => player.playbackStatus == MediaState.completed,
          'The cold seed has ended with its batch still pending.');
      final initial = [
        'radioTail01',
        'radioTail02',
        'radioTail03',
        'radioTail04',
        'radioTail05'
      ];
      final firstPage = catalog.requests.single;
      firstPage.partial!([_PlayableRadioTrack(song(initial.first))]);
      await _waitForRadio(
          () =>
              player.state.currentQueueId == initial.first &&
              player.state.isPlaying,
          'A verified partial advances at EOF while the catalog page is pending.');
      expect(firstPage.result.isCompleted, isFalse);
      catalog.requests.single.result.complete([
        for (final id in initial) _PlayableRadioTrack(song(id)),
      ]);
      await _waitForRadio(
          () =>
              player.state.currentQueueId == initial.first &&
              player.state.isPlaying &&
              catalog.requests.length == 2,
          'Arrival of the batch advances exactly once after EOF.');
      expect(player.state.playQueue, initial.skip(1));
      player.removeVideoFromQueue(initial.last);
      player.playNext();
      await _waitForRadio(
          () =>
              player.state.currentQueueId == initial[1] &&
              catalog.requests.length == 2,
          'The queue advances while a second batch is pending.');
      expect(player.state.playQueue, [initial[2], initial[3]]);
      final manual = song('radioManual');
      player.enqueueQueueCopies([manual], next: true);
      player.removeVideoFromQueue(initial[3]);
      expect(player.state.playQueue, [manual.videoId, initial[2]]);
      final fresh = ['radioNew001', 'radioNew002', 'radioNew003'];
      catalog.requests[1].result.complete([
        for (final id in [
          seed.videoId,
          initial[0],
          initial[3],
          initial[4],
          manual.videoId,
          ...fresh
        ])
          _PlayableRadioTrack(song(id)),
      ]);
      await _waitForRadio(() => player.state.playQueue.contains(fresh.last),
          'Radio appends unheard recommendations after the user-edited tail.');
      expect(player.state.playQueue, [manual.videoId, initial[2], ...fresh]);
      await _waitForRadio(() => catalog.requests.length == 3,
          'Radio requests more suggestions while the lookahead is below ten.');
      final extra = List.generate(6, (index) => 'radioExtra$index');
      catalog.requests[2].result.complete([
        _PlayableRadioTrack(song('radioSilent').copyWith(lengthSeconds: 0)),
        _PlayableRadioTrack(song('radioFuture').copyWith(isUpcoming: true)),
        for (final id in [...extra, extra.first]) _PlayableRadioTrack(song(id)),
      ]);
      await _waitForRadio(() => player.state.playQueue.length == 10,
          'The rolling queue reaches ten playable upcoming recordings.');
      expect(player.state.playQueue,
          [manual.videoId, initial[2], ...fresh, ...extra.take(5)]);
      player.playNext();
      await _waitForRadio(
          () =>
              player.state.currentQueueId == manual.videoId &&
              player.state.playQueue.contains(extra.last),
          'One advance uses the verified overflow to restore the lookahead.');
      expect(player.state.videos.map((v) => v.videoId).toSet().length,
          player.state.videos.length);
      expect(player.state.playQueue, [initial[2], ...fresh, ...extra]);
      expect(catalog.requests, hasLength(3));
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Music radio searches past three unproductive anchors',
      (tester) async {
    await _withRadioPlayer(tester, (player, platform, handler, server) async {
      Video song(String id) => _playableVideo(id, server, music: true);
      final seed = song('radioSeed01');
      final catalog = _RadioCatalog();
      await player.playMusicSongRadio(seed,
          queueTitle: 'Related radio', catalog: catalog);
      await _waitForRadio(
          () => catalog.requests.isNotEmpty, 'Radio starts from its seed.');
      final first = List.generate(6, (index) => 'radioFirst$index');
      catalog.requests[0].result.complete([
        for (final id in first) _PlayableRadioTrack(song(id)),
      ]);
      for (var page = 1; page <= 4; page++) {
        await _waitForRadio(() => catalog.requests.length > page,
            'Radio checks another unqueried anchor.');
        catalog.requests[page].result.complete([_PlayableRadioTrack(seed)]);
      }
      await _waitForRadio(() => catalog.requests.length == 6,
          'Remaining unqueried anchors can still complete the lookahead.');
      final tail = List.generate(4, (index) => 'radioExtra$index');
      catalog.requests[5].result.complete([
        for (final id in tail) _PlayableRadioTrack(song(id)),
      ]);
      await _waitForRadio(() => player.state.playQueue.length == 10,
          'The later productive anchor brings the lookahead to ten.');
      expect(player.state.playQueue, [...first, ...tail]);
      expect(catalog.requests.map((request) => request.seed).toSet(),
          hasLength(6));
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  for (final stalled in [false, true]) {
    final boundary = stalled ? 'at a stalled last song' : 'at EOF';
    testWidgets('Music radio recovers a transient catalog failure $boundary',
        (tester) async {
      await _withRadioPlayer(tester, (player, platform, handler, server) async {
        final seed = _playableVideo('radioSeed01', server, music: true);
        final next = _playableVideo('radioNext01', server, music: true);
        final catalog = _RadioCatalog();
        await player.playMusicSongRadio(seed,
            queueTitle: 'Related radio', catalog: catalog);
        await _waitForRadio(
            () => player.state.isPlaying && catalog.requests.isNotEmpty,
            'The seed has started with a pending request.');
        if (stalled) {
          expect(
              player.trySkipStalledMusicOccurrence(
                  generation: player.backendPlaybackGeneration,
                  occurrenceId: seed.videoId),
              isTrue);
          expect(
              player.isMusicQueueOccurrenceUnavailable(seed.videoId), isTrue);
        } else {
          platform.loaded(seed.videoId).single.report(
              ProcessingStateMessage.completed, const Duration(seconds: 30));
          await _waitForRadio(
              () => player.playbackStatus == MediaState.completed,
              'The seed is waiting at the end of the available queue.');
        }
        catalog.requests.single.result
            .completeError(TimeoutException('Catalog'));
        await _waitForRadio(() => catalog.requests.length == 2,
            'The rolling queue retries the temporary connection failure.');
        expect(player.playlistLoadingError, isNull);
        expect(catalog.requests.last.seed, seed.videoId);
        catalog.requests.last.result.complete([_PlayableRadioTrack(next)]);
        await _waitForRadio(
            () =>
                player.state.currentQueueId == next.videoId &&
                player.state.isPlaying,
            'The first verified result unblocks the pending advance.');
        expect(player.playlistLoadingError, isNull);
      });
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets('Music radio respects a pause while waiting at EOF',
      (tester) async {
    await _withRadioPlayer(tester, (player, platform, handler, server) async {
      final seed = _playableVideo('radioSeed01', server, music: true);
      final catalog = _RadioCatalog();
      await player.playMusicSongRadio(seed,
          queueTitle: 'Related radio', catalog: catalog);
      await _waitForRadio(
          () =>
              catalog.requests.isNotEmpty &&
              platform.loaded(seed.videoId).any((p) => p.plays == 1) &&
              player.state.isPlaying,
          'The active seed has a pending batch.');
      final decoder = platform.loaded(seed.videoId).single;
      decoder.report(
          ProcessingStateMessage.completed, const Duration(seconds: 30));
      await _waitForRadio(() => player.playbackStatus == MediaState.completed,
          'The seed waits at EOF.');
      await handler.pause();
      final tail = ['radioNext01', 'radioNext02', 'radioNext03'];
      catalog.requests.single.result.complete([
        for (final id in tail)
          _PlayableRadioTrack(_playableVideo(id, server, music: true)),
      ]);
      await _waitForRadio(() => player.state.playQueue.isNotEmpty,
          'Suggestions still populate the paused queue.');
      expect(player.state.currentQueueId, seed.videoId);
      expect(player.state.playQueue, tail);
      expect(player.state.isPlaying, isFalse);
      expect(platform.loaded(tail.first).every((p) => p.plays == 0), isTrue);
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Music radio stops requesting an exhausted catalog',
      (tester) async {
    await _withRadioPlayer(tester, (player, platform, handler, server) async {
      final seed = _playableVideo('radioSeed01', server, music: true);
      final catalog = _RadioCatalog();
      await player.playMusicSongRadio(seed,
          queueTitle: 'Related radio', catalog: catalog);
      await _waitForRadio(
          () => catalog.requests.isNotEmpty, 'The seed requests suggestions.');
      catalog.requests.single.result.complete([_PlayableRadioTrack(seed)]);
      await _waitForRadio(() => player.playlistComplete,
          'Only the original seed was returned, so the radio source is exhausted.');
      player.playNext();
      await Future<void>.delayed(Duration.zero);
      expect(catalog.requests, hasLength(1));
      expect(player.state.currentQueueId, seed.videoId);
      expect(player.state.playQueue, isEmpty);
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Music radio restarts an already completed seed', (tester) async {
    await _withRadioPlayer(tester, (player, platform, handler, server) async {
      final seed = _playableVideo('radioSeed01', server, music: true);
      await player.playVideo([seed], audio: true, fromMusic: true);
      await _waitForRadio(
          () => player.state.isPlaying, 'The original recording started.');
      expect(player.canKeepMountedMusicSongRadioSeed(seed), isTrue);
      final other = WatchVideoSelection.bind(
          seed, const Server(url: 'https://other-instance.example'));
      expect(player.canKeepMountedMusicSongRadioSeed(other), isFalse);
      final native = platform.loaded(seed.videoId).single;
      native.report(
          ProcessingStateMessage.completed, const Duration(seconds: 30));
      await _waitForRadio(() => player.playbackStatus == MediaState.completed,
          'The original recording reached EOF.');
      expect(player.canKeepMountedMusicSongRadioSeed(seed), isFalse);
      final catalog = _RadioCatalog();
      await player.playMusicSongRadio(seed,
          queueTitle: 'Related radio', catalog: catalog);
      await _waitForRadio(
          () => player.state.isPlaying && catalog.requests.isNotEmpty,
          'The completed recording plays again while radio loads.');
      expect(player.runtimeAudioDecoder!.audioPlayer!.position,
          lessThan(const Duration(seconds: 30)));
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Music radio waits for explicit retry after a partial refusal',
      (tester) async {
    await _withRadioPlayer(tester, (player, platform, handler, server) async {
      final seed = _playableVideo('radioSeed01', server, music: true);
      final next = _playableVideo('radioNext01', server, music: true);
      final catalog = _RadioCatalog();
      await player.playMusicSongRadio(seed,
          queueTitle: 'Related radio', catalog: catalog);
      await _waitForRadio(
          () => catalog.requests.isNotEmpty, 'The radio lookup started.');
      catalog.refuse!();
      catalog.requests.single.result.complete([_PlayableRadioTrack(next)]);
      await _waitForRadio(
          () =>
              player.playlistLoadingError != null &&
              player.state.playQueue.isNotEmpty,
          'The verified first result survives the instance refusal.');
      expect(player.state.playQueue, [next.videoId]);
      player.playNext();
      await _waitForRadio(() => player.state.currentQueueId == next.videoId,
          'The verified result can play.');
      expect(catalog.requests, hasLength(1));
      expect(player.playlistLoadingError, isNotNull);
      player.retryPlaylistLoading();
      await _waitForRadio(() => catalog.requests.length == 2,
          'Explicit Retry requests another batch.');
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  for (final stalled in [false, true]) {
    final boundary = stalled ? 'a stalled song' : 'EOF';
    testWidgets(
        'Music radio plays a manual successor while $boundary awaits a page',
        (tester) async {
      await _withRadioPlayer(tester, (player, platform, handler, server) async {
        final seed = _playableVideo('radioSeed01', server, music: true);
        final manual = _playableVideo('radioManual', server, music: true);
        final catalog = _RadioCatalog();
        await player.playMusicSongRadio(seed,
            queueTitle: 'Related radio', catalog: catalog);
        await _waitForRadio(
            () => player.state.isPlaying && catalog.requests.isNotEmpty,
            'The seed plays with a pending radio request.');
        if (stalled) {
          expect(
              player.trySkipStalledMusicOccurrence(
                  generation: player.backendPlaybackGeneration,
                  occurrenceId: seed.videoId),
              isTrue);
        } else {
          platform.loaded(seed.videoId).single.report(
              ProcessingStateMessage.completed, const Duration(seconds: 30));
          await _waitForRadio(
              () => player.playbackStatus == MediaState.completed,
              'The seed ends before the page arrives.');
        }
        player.enqueueQueueCopies([manual], next: true);
        await _waitForRadio(
            () =>
                player.state.currentQueueId == manual.videoId &&
                player.state.isPlaying,
            'The manually queued song satisfies the pending handoff.');
        final related = _playableVideo('radioNext01', server, music: true);
        catalog.requests.single.result.complete([_PlayableRadioTrack(related)]);
        await _waitForRadio(
            () => player.state.playQueue.contains(related.videoId),
            'Radio still appends to the current queue.');
        expect(player.state.currentQueueId, manual.videoId);
      });
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets('Music radio drains verified overflow after a partial refusal',
      (tester) async {
    await _withRadioPlayer(tester, (player, platform, handler, server) async {
      var now = DateTime.utc(2026, 12, 14);
      final probes = <String>[];
      usePlayableMusicFixtures(db,
          clock: () => now,
          verify: (candidate) async {
            probes.add(candidate.videoId);
            return true;
          });
      Video song(String id) => _playableVideo(id, server, music: true);
      final seed = song('radioSeed01');
      final catalog = _RadioCatalog();
      await player.playMusicSongRadio(seed,
          queueTitle: 'Related radio', catalog: catalog);
      await _waitForRadio(
          () => player.state.isPlaying && catalog.requests.isNotEmpty,
          'The seed is playing.');
      await platform
          .loaded(seed.videoId)
          .single
          .advanceNativePlayback(player.runtimeAudioDecoder!);
      catalog.requests[0].result.complete([
        for (var index = 0; index < 6; index++)
          _PlayableRadioTrack(song('radioFirst$index')),
      ]);
      await _waitForRadio(() => catalog.requests.length == 2,
          'The second catalog lookup is pending.');
      final manual = song('radioManual');
      final manualB = song('radioManuB1');
      final manualC = song('radioManuC1');
      player.enqueueQueueCopies([manual, manual, manualB, manualC], next: true);
      expect(player.state.playQueue, hasLength(10));
      catalog.refuse!();
      final more = ['radioExtra1', 'radioExtra2', 'radioExtra3'];
      catalog.requests[1].result.complete([
        for (final id in more) _PlayableRadioTrack(song(id)),
      ]);
      await _waitForRadio(
          () =>
              player.playlistLoadingError != null &&
              player.state.playQueue.contains(more.first),
          'Two manual copies count as one recording in the lookahead.');
      expect(player.state.playQueue, hasLength(11));
      expect(player.state.playQueue, isNot(contains(more[1])));
      now = now.add(const Duration(minutes: 9));
      player.removeVideoFromQueue(manualB.videoId);
      await _waitForRadio(() => player.state.playQueue.contains(more[1]),
          'The next verified song fills the vacancy during refusal.');
      player.removeVideoFromQueue(manualC.videoId);
      await _waitForRadio(() => player.state.playQueue.contains(more[2]),
          'The final verified song also remains available.');
      expect(player.playlistLoadingError, isNotNull);
      expect(catalog.requests, hasLength(2));
      expect(probes.where((id) => id == more[1]), hasLength(2));
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Music radio respects Retry-After before explicit retry',
      (tester) async {
    await _withRadioPlayer(tester, (player, platform, handler, server) async {
      final seed = _playableVideo('radioSeed01', server, music: true);
      final catalog = _RadioCatalog();
      await player.playMusicSongRadio(seed,
          queueTitle: 'Related radio', catalog: catalog);
      await _waitForRadio(() => catalog.requests.isNotEmpty,
          'The radio catalog has a pending request.');
      const cooldown = Duration(milliseconds: 300);
      catalog.requests.single.result.completeError(InvidiousServiceError(
          'Too many requests',
          statusCode: 429,
          retryAfter: cooldown));
      await _waitForRadio(() => player.playlistLoadingError != null,
          'The rate limit is visible in the active queue.');
      player.retryPlaylistLoading();
      expect(player.playlistLoadingError, isNotNull);
      expect(catalog.requests, hasLength(1));
      await Future<void>.delayed(cooldown);
      expect(catalog.requests, hasLength(1));
      player.retryPlaylistLoading();
      await _waitForRadio(() => catalog.requests.length == 2,
          'Explicit retry is accepted after the cooldown.');
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Music radio retires when its service revision changes',
      (tester) async {
    await _withRadioPlayer(tester, (player, platform, handler, server) async {
      final seed = _playableVideo('radioSeed01', server, music: true);
      final related = _playableVideo('radioNext01', server, music: true);
      final catalog = _RadioCatalog();
      await player.playMusicSongRadio(seed,
          queueTitle: 'Related radio', catalog: catalog);
      await _waitForRadio(
          () => player.state.isPlaying && catalog.requests.isNotEmpty,
          'The seed plays with a pending radio request.');
      expect(player.playlistComplete, isFalse);
      service.clearSessionCaches();
      expect(player.playlistComplete, isTrue);
      expect(player.isPlaylistLoading, isFalse);
      catalog.requests.single.result.complete([_PlayableRadioTrack(related)]);
      await Future<void>.delayed(Duration.zero);
      expect(player.state.playQueue, isEmpty);
      expect(player.state.currentQueueId, seed.videoId);
      expect(catalog.requests, hasLength(1));
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Music radio retries a failed batch without restarting its seed',
      (tester) async {
    await _withRadioPlayer(tester, (player, platform, handler, server) async {
      final seed = _playableVideo('radioSeed01', server, music: true);
      final catalog = _RadioCatalog();
      await player.playMusicSongRadio(seed,
          queueTitle: 'Related radio', catalog: catalog);
      await _waitForRadio(
          () =>
              catalog.requests.isNotEmpty &&
              platform.loaded(seed.videoId).any((p) => p.plays == 1),
          'The seed plays while radio is pending.');
      final decoder = platform.loaded(seed.videoId).single;
      catalog.requests.single.result
          .completeError(StateError('temporary failure'));
      await _waitForRadio(() => player.playlistLoadingError != null,
          'The catalog error is available for retry.');
      expect(player.state.playQueue, isEmpty);
      expect(catalog.requests, hasLength(1));
      player.retryPlaylistLoading();
      await _waitForRadio(() => catalog.requests.length == 2,
          'An explicit retry makes a fresh lookup.');
      final tail = ['radioNext01', 'radioNext02', 'radioNext03'];
      catalog.requests.last.result.complete([
        for (final id in tail)
          _PlayableRadioTrack(_playableVideo(id, server, music: true)),
      ]);
      await _waitForRadio(() => player.state.playQueue.isNotEmpty,
          'The successful retry appends to the original seed.');
      expect(player.state.currentQueueId, seed.videoId);
      expect(player.state.playQueue, tail);
      expect(player.playlistLoadingError, isNull);
      expect(platform.loaded(seed.videoId).single, same(decoder));
      expect(decoder.loads, hasLength(1));
      expect(decoder.plays, 1);
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  test('Android audio retains instance URI and headers at the native boundary',
      () async {
    final originalTarget = debugDefaultTargetPlatformOverride;
    final originalPlatform = JustAudioPlatform.instance;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final platform = _TransportPlatform();
    JustAudioPlatform.instance = platform;
    db = await SembastSqfDb.createInMemory();
    final app = TestAppCubit(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    final settings = TestSettingsCubit(SettingsState.init(), app);
    final player = TestPlayerCubit(PlayerState.init(null), settings);
    final audio =
        _AudioWithoutAutostart(const AudioPlayerState(), player, settings);
    try {
      audio.initPlayer();
      const source = 'https://instance.example/videoplayback?itag=140';
      const headers = {
        'X-Instance-Key': 'test-only',
        'Authorization': 'Bearer test-only',
      };
      await audio.audioPlayer!
          .setAudioSource(AudioSource.uri(Uri.parse(source), headers: headers));

      final sent =
          _uriSources(platform.player!.loads.single.audioSourceMessage.toMap())
              .single;
      expect(sent['uri'], source);
      expect(sent['headers'], headers);
    } finally {
      await audio.close();
      await player.close();
      await settings.close();
      await app.close();
      await db.close();
      JustAudioPlatform.instance = originalPlatform;
      debugDefaultTargetPlatformOverride = originalTarget;
    }
  });

  test('an unavailable Android offload preference leaves a source paused',
      () async {
    final originalTarget = debugDefaultTargetPlatformOverride;
    final originalPlatform = JustAudioPlatform.instance;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final platform = _TransportPlatform();
    JustAudioPlatform.instance = platform;
    addTearDown(() {
      JustAudioPlatform.instance = originalPlatform;
      debugDefaultTargetPlatformOverride = originalTarget;
    });
    final decoder = AudioPlayer();
    addTearDown(decoder.dispose);
    await decoder.preferAndroidMusicOffload();
    expect(platform.players, isEmpty);
    await decoder.setAudioSource(
        AudioSource.uri(Uri.parse('https://instance.example/song.m4a')),
        initialPosition: const Duration(seconds: 7));
    final native = platform.player!;
    final channel =
        MethodChannel('com.ryanheise.just_audio.methods.${native.id}');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      throw PlatformException(code: 'unsupported-output');
    });

    await decoder.preferAndroidMusicOffload();

    expect(calls, ['preferMusicOffload']);
    expect(decoder.playing, isFalse);
    expect(native.plays, 0);
    expect(native.loads.single.initialPosition, const Duration(seconds: 7));
  });
}
