import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

class _AudioPlatform extends JustAudioPlatform {
  PlatformException? loadError;
  PlatformException? initializationError;
  _Player? player;
  int initializations = 0;
  bool warmMusicDecoders = false;
  Map<dynamic, dynamic>? musicOptions;
  final disposed = <String>[];
  final initializing = Completer<_Player>();
  Completer<void>? holdInitialization;
  List<AudioEffectMessage> initialEffects = [];

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    initializations++;
    warmMusicDecoders = request.toMap()['warmMusicDecoders'] == true;
    musicOptions = request.toMap()['androidMusicPlayerOptions'] as Map?;
    initialEffects = request.androidAudioEffects;
    if (initializationError case final error?) throw error;
    final native = player = _Player(request.id, loadError);
    if (!initializing.isCompleted) initializing.complete(native);
    await holdInitialization?.future;
    return native;
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
          DisposeAllPlayersRequest request) async =>
      DisposeAllPlayersResponse();

  @override
  Future<DisposePlayerResponse> disposePlayer(
      DisposePlayerRequest request) async {
    disposed.add(request.id);
    await player?.events.close();
    return DisposePlayerResponse();
  }
}

class _Player extends AudioPlayerPlatform {
  final PlatformException? loadError;
  final completion = Completer<PlayResponse>();
  int plays = 0;
  int pauses = 0;
  int? loadRevision;
  final settings = <Object>[];
  PlatformException? seekError;
  Map<dynamic, dynamic>? loadPayload;
  final events = StreamController<PlaybackEventMessage>.broadcast();

  _Player(super.id, this.loadError);

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => events.stream;

  PlaybackEventMessage event(
          {int? errorCode,
          String? errorMessage,
          int? sessionId,
          Duration position = Duration.zero}) =>
      PlaybackEventMessage(
        processingState: errorCode == null
            ? ProcessingStateMessage.ready
            : ProcessingStateMessage.idle,
        updateTime: DateTime.now(),
        updatePosition: position,
        bufferedPosition: Duration.zero,
        duration: const Duration(seconds: 30),
        icyMetadata: null,
        currentIndex: 0,
        androidAudioSessionId: sessionId,
        errorCode: errorCode,
        errorMessage: errorMessage,
      );

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    loadPayload = request.audioSourceMessage.toMap();
    loadRevision = request.toMap()['videreLoadRevision'] as int?;
    if (loadError != null) throw loadError!;
    events.add(event());
    return LoadResponse(duration: const Duration(seconds: 30));
  }

  @override
  Future<PlayResponse> play(PlayRequest request) {
    plays++;
    return completion.future;
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    pauses++;
    return PauseResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    if (seekError != null) throw seekError!;
    return SeekResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async {
    settings.add(('volume', request.volume));
    return SetVolumeResponse();
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async {
    settings.add(('speed', request.speed));
    return SetSpeedResponse();
  }

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async {
    settings.add(('pitch', request.pitch));
    return SetPitchResponse();
  }

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
      SetSkipSilenceRequest request) async {
    settings.add(('skipSilence', request.enabled));
    return SetSkipSilenceResponse();
  }

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async {
    settings.add(('loop', request.loopMode));
    return SetLoopModeResponse();
  }

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
      SetShuffleModeRequest request) async {
    settings.add(('shuffle', request.shuffleMode));
    return SetShuffleModeResponse();
  }

  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
          SetShuffleOrderRequest request) async =>
      SetShuffleOrderResponse();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _AudioPlatform platform;
  late JustAudioPlatform originalPlatform;
  late AudioPlayer player;
  TargetPlatform? originalTargetPlatform;

  setUp(() {
    originalTargetPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    originalPlatform = JustAudioPlatform.instance;
    platform = _AudioPlatform();
    JustAudioPlatform.instance = platform;
    player = AudioPlayer(
      handleInterruptions: false,
      androidApplyAudioAttributes: false,
      handleAudioSessionActivation: false,
    );
  });

  tearDown(() async {
    await player.dispose();
    JustAudioPlatform.instance = originalPlatform;
    debugDefaultTargetPlatformOverride = originalTargetPlatform;
  });

  Future<void> enableAndroidMusicStartup() async {
    await player.dispose();
    player = AudioPlayer(
      androidMusicStartup: true,
      handleInterruptions: false,
      androidApplyAudioAttributes: false,
      handleAudioSessionActivation: false,
    );
  }

  test('bundled Music initialization applies settings and a newer volume',
      () async {
    await enableAndroidMusicStartup();
    await player.setVolume(.8);
    await player.setSpeed(1.25);
    await player.setPitch(.9);
    await player.setSkipSilenceEnabled(true);
    await player.setLoopMode(LoopMode.one);
    await player.setShuffleModeEnabled(true);
    final gate = platform.holdInitialization = Completer<void>();
    final initialization = player.initializeAndroidPlayer();
    final native = await platform.initializing.future;
    expect(platform.musicOptions, {
      'volume': .8,
      'speed': 1.25,
      'pitch': .9,
      'skipSilence': true,
      'loopMode': LoopMode.one.index,
      'shuffleModeEnabled': true,
    });
    final mute = player.setVolume(0);
    gate.complete();
    expect(await initialization, isTrue);
    await mute;
    expect(native.settings, everyElement(('volume', 0.0)));
    expect(native.settings, isNotEmpty);
    expect(native.plays, 0);
    expect(native.loadPayload, isNull);

    await player.setUrl('https://instance.example/selected.webm');
    expect(platform.initializations, 1);
    expect(platform.player, same(native));
    expect(native.loadPayload, isNotNull);
  });

  for (final action in [
    'refuse',
    'error',
    'pause',
    'reload',
    'accept',
    'lateError'
  ]) {
    test('guarded Android Music Play honors the native outcome ($action)',
        () async {
      await enableAndroidMusicStartup();
      await player.setUrl('https://instance.example/selected.webm');
      final native = platform.player!;
      final channel =
          MethodChannel('com.ryanheise.just_audio.methods.${native.id}');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final dispatched = Completer<void>();
      final response = Completer<bool>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'playReady');
        expect(call.arguments, {
          'videreLoadRevision': native.loadRevision,
          'preferMusicOffload': true,
        });
        dispatched.complete();
        return response.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final failures = <Object>[];
      final start = player.playReady(
          canPlay: () => true,
          onError: failures.add,
          preferAndroidMusicOffload: true);
      await dispatched.future;
      expect(player.playing, isFalse);
      if (action == 'pause') await player.pause();
      if (action == 'reload') {
        await player.setUrl('https://instance.example/replacement.webm');
      }
      if (action == 'error') {
        response.completeError(PlatformException(code: '2004'));
      } else {
        response.complete(action != 'refuse');
      }
      final accepted = action == 'accept' || action == 'lateError';
      expect(await start, accepted);
      expect(player.playing, accepted);
      expect(native.plays, 0);
      expect(native.pauses, action == 'pause' || action == 'reload' ? 1 : 0);
      if (action == 'lateError') {
        final error = player.errorStream.first;
        native.events
            .add(native.event(errorCode: 2004, errorMessage: 'Decode failed'));
        expect(await error, isA<PlayerException>());
      }
      if (action == 'error') {
        expect(failures.single, isA<PlayerException>());
      } else {
        expect(failures, isEmpty);
      }
    });
  }

  test('existing exception constructor defaults to an unclassified error', () {
    final error = PlayerException(0, 'Source error', 0);
    expect(error.backendRetryable, isFalse);
    expect(error.mediaOriginBlocked, isFalse);
    expect(error.mediaAccessRefused, isFalse);
    expect(error.uploadUnavailable, isFalse);
    expect(error.renditionUnplayable, isFalse);
    expect(error.hasInstanceCooldown, isFalse);
  });

  test('preparing an Android player loads no media and reuses the player',
      () async {
    expect(await player.initializeAndroidPlayer(), isTrue);
    expect(platform.warmMusicDecoders, isTrue);
    final native = platform.player!;
    expect(native.settings, [('volume', 1.0)]);
    expect(platform.initializations, 1);
    expect(native.loadPayload, isNull);
    expect(player.processingState, ProcessingState.idle);
    expect(player.playing, isFalse);

    await player.setUrl('https://instance.example/audio.webm');
    expect(platform.initializations, 1);
    expect(platform.player, same(native));
    expect(native.loadPayload, isNotNull);
  });

  test('empty Android setup applies every non-default playback setting',
      () async {
    await player.setVolume(0.7);
    await player.setSpeed(1.25);
    await player.setPitch(0.85);
    await player.setSkipSilenceEnabled(true);
    await player.setLoopMode(LoopMode.one);
    await player.setShuffleModeEnabled(true);
    expect(await player.initializeAndroidPlayer(), isTrue);
    expect(platform.player!.settings, [
      ('volume', 0.7),
      ('speed', 1.25),
      ('pitch', 0.85),
      ('skipSilence', true),
      ('loop', LoopModeMessage.one),
      ('shuffle', ShuffleModeMessage.all),
    ]);
    expect(platform.player!.plays, 0);
    expect(platform.player!.loadPayload, isNull);
  });

  test(
      'ready Play dispatches before completion and forwards late native errors',
      () async {
    await player.setUrl('https://instance.example/audio.webm');
    final native = platform.player!;
    final failure = Completer<Object>();
    expect(
        await player.playReady(canPlay: () => true, onError: failure.complete),
        isTrue);
    expect(native.plays, 1);
    expect(player.playing, isTrue);
    expect(native.completion.isCompleted, isFalse);
    native.completion.completeError(PlatformException(code: '2004'));
    expect(await failure.future, isA<PlayerException>());
  });

  for (final action in ['pause', 'supersede', 'reload']) {
    test('ready Play rechecks admission after focus ($action)', () async {
      await player.setUrl('https://instance.example/audio.webm');
      final native = platform.player!;
      var admitted = true;
      final errors = <Object>[];
      final request =
          player.playReady(canPlay: () => admitted, onError: errors.add);
      if (action == 'pause') await player.pause();
      if (action == 'supersede') admitted = false;
      if (action == 'reload') {
        await player.setUrl('https://instance.example/next.webm');
      }
      expect(await request, isFalse);
      expect(native.plays, 0);
      expect(player.playing, isFalse);
      expect(errors, isEmpty);
    });
  }

  test('ordinary Android loads do not request Music codec discovery', () async {
    await player.setUrl('https://instance.example/audio.webm');
    expect(platform.warmMusicDecoders, isFalse);
    expect(platform.player!.settings, [
      ('volume', 1.0),
      ('speed', 1.0),
      ('pitch', 1.0),
      ('skipSilence', false),
      ('loop', LoopModeMessage.off),
      ('shuffle', ShuffleModeMessage.none),
    ]);
  });

  test('publishes an album playlist edit only after native acceptance',
      () async {
    final first = ProgressiveAudioSource(Uri.file('/music/first.flac'));
    final second = ProgressiveAudioSource(Uri.file('/music/second.flac'));
    await player.setAudioSource(first);
    final native = platform.player!;
    final channel =
        MethodChannel('com.ryanheise.just_audio.methods.${native.id}');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late bool applyEdit;
    final edits = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      edits.add(call);
      return applyEdit;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    applyEdit = false;
    expect(await player.appendAndroidLocalSuccessor(second, nativeRevision: 7),
        isFalse);
    expect(player.sequence, [first]);
    applyEdit = true;
    expect(await player.appendAndroidLocalSuccessor(second, nativeRevision: 7),
        isTrue);
    expect(player.sequence, [first, second]);
    expect(edits.last.method, 'appendLocalSuccessor');
    expect(edits.last.arguments['nativeRevision'], 7);
    expect(edits.last.arguments['source']['uri'], second.uri.toString());

    applyEdit = false;
    expect(
        await player.trimAndroidLocalSuccessor(second,
            nativeRevision: 7, removePrevious: false),
        isFalse);
    expect(player.sequence, [first, second]);
    applyEdit = true;
    expect(
        await player.trimAndroidLocalSuccessor(second,
            nativeRevision: 7, removePrevious: true),
        isTrue);
    expect(edits.last.method, 'trimLocalSuccessor');
    expect(edits.last.arguments['index'], 0);
    expect(player.sequence, [second]);
    expect(platform.initializations, 1);
    expect(platform.player, same(native));
  });

  test('cache-only album preparation loses authority when the source changes',
      () async {
    await player.setUrl('file:///music/first.mp3');
    final native = platform.player!;
    final channel =
        MethodChannel('com.ryanheise.just_audio.methods.${native.id}');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final started = Completer<void>();
    final acknowledge = Completer<bool>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'prepareCachedAlbumSuccessor');
      expect(call.arguments['nativeRevision'], 7);
      started.complete();
      return acknowledge.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final cacheUri = Uri.parse('videre-cache://music/prepared');
    expect(
        await player.prepareAndroidCachedAlbumSuccessor(
            ProgressiveAudioSource(cacheUri),
            nativeRevision: 7),
        isFalse);
    final prepared = player.prepareAndroidCachedAlbumSuccessor(
        ProgressiveAudioSource(cacheUri, playbackCache: {
          'cachedMusic': {'rendition': 'prepared'},
        }),
        nativeRevision: 7);
    await started.future;
    await player.setUrl('file:///music/different.mp3');
    acknowledge.complete(true);
    expect(await prepared, isFalse);
    expect(player.sequence.length, 1);
  });

  test('disposing before initialization finishes releases the empty player',
      () async {
    final gate = platform.holdInitialization = Completer<void>();
    final warming = player
        .initializeAndroidPlayer()
        .onError<PlayerInterruptedException>((_, __) => false);
    final native = await platform.initializing.future;
    final disposing = player.dispose();
    gate.complete();
    await warming;
    await disposing;
    expect(native.loadPayload, isNull);
    expect(platform.disposed, [native.id]);
  });

  test('failed Android initialization can still release Dart resources',
      () async {
    final failure = PlatformException(code: 'initialization_failure');
    platform.initializationError = failure;
    await expectLater(player.initializeAndroidPlayer(), throwsA(same(failure)));
    await player.dispose();
    expect(await player.processingStateStream.last, ProcessingState.idle);
  });

  test('a failed seek carries the native source error to the waiting caller',
      () async {
    await player.setUrl('https://instance.example/audio.webm');
    final native = platform.player!;
    native.seekError = PlatformException(
        code: '0',
        message: 'Source error',
        details: {'index': 0, 'backendRetryable': true});
    await expectLater(
        player.seek(const Duration(seconds: 12)),
        throwsA(isA<PlayerException>()
            .having((e) => e.code, 'code', 0)
            .having((e) => e.index, 'index', 0)
            .having((e) => e.backendRetryable, 'backendRetryable', isTrue)));
    native.seekError = null;
    await player.seek(Duration.zero);
  });

  for (final classification in [
    'mediaAccessRefused',
    'uploadUnavailable',
    'hasInstanceCooldown',
    'renditionUnplayable',
  ]) {
    test('load errors deliver $classification', () async {
      final details = {'index': 0, classification: true};
      final source =
          AudioSource.uri(Uri.parse('https://instance.example/videoplayback'));
      platform.loadError = PlatformException(
          code: '0', message: 'Source error', details: details);
      final matcher = isA<PlayerException>()
          .having((e) => e.backendRetryable, 'backendRetryable', isFalse)
          .having((e) => e.mediaAccessRefused, 'mediaAccessRefused',
              classification == 'mediaAccessRefused')
          .having((e) => e.uploadUnavailable, 'uploadUnavailable',
              classification == 'uploadUnavailable')
          .having((e) => e.renditionUnplayable, 'renditionUnplayable',
              classification == 'renditionUnplayable')
          .having((e) => e.hasInstanceCooldown, 'hasInstanceCooldown',
              classification == 'hasInstanceCooldown');
      await expectLater(player.setAudioSource(source), throwsA(matcher));
    });
    test('runtime event carries $classification only for its matching source',
        () async {
      final source =
          AudioSource.uri(Uri.parse('https://instance.example/videoplayback'));
      await player.setAudioSource(source);
      final native = platform.player!;
      final result = player.errorStream.first;
      native.events.addError(PlatformException(
          code: '0',
          message: 'Source error',
          details: {'index': 0, classification: true}));
      native.events
          .add(native.event(errorCode: 0, errorMessage: 'Source error'));
      final error = await result;
      expect(error.backendRetryable, isFalse);
      expect(error.mediaAccessRefused, classification == 'mediaAccessRefused');
      expect(error.uploadUnavailable, classification == 'uploadUnavailable');
      expect(
          error.renditionUnplayable, classification == 'renditionUnplayable');
      expect(
          error.hasInstanceCooldown, classification == 'hasInstanceCooldown');
      await player.setAudioSource(source);
      final next = player.errorStream.first;
      platform.player!.events.add(
          platform.player!.event(errorCode: 0, errorMessage: 'Source error'));
      final unrelated = await next;
      expect(unrelated.mediaAccessRefused, isFalse);
      expect(unrelated.uploadUnavailable, isFalse);
      expect(unrelated.renditionUnplayable, isFalse);
      expect(unrelated.hasInstanceCooldown, isFalse);
    });
  }

  for (final (status, expected) in [
    (502, 502),
    (503, 503),
    (504, 504),
    (403, null),
    ('502', null),
    (null, null)
  ]) {
    final label = 'DASH gateway status $status (${status.runtimeType})';
    final uri = Uri.parse('https://instance.example/media.mpd');
    final error = PlatformException(
        code: '0',
        message: 'Source error',
        details: {'index': 0, 'manifestHttpStatus': status});
    test('$label on load', () async {
      platform.loadError = error;
      await expectLater(
          player.setAudioSource(AudioSource.uri(uri)),
          throwsA(isA<PlayerException>().having(
              (e) => e.manifestHttpStatus, 'manifest status', expected)));
    });
    test('$label follows only its source', () async {
      await player.setAudioSource(AudioSource.uri(uri));
      final reported = player.errorStream.first;
      platform.player!.events.addError(error);
      platform.player!.events.add(
          platform.player!.event(errorCode: 0, errorMessage: 'Source error'));
      expect((await reported).manifestHttpStatus, expected);
      await player.setAudioSource(AudioSource.uri(uri.resolve('other.mpd')));
      final unrelated = player.errorStream.first;
      platform.player!.events.add(
          platform.player!.event(errorCode: 0, errorMessage: 'Source error'));
      expect((await unrelated).manifestHttpStatus, isNull);
    });
  }

  for (final failure in AndroidMediaFailure.values) {
    final platformError = PlatformException(
        code: '0',
        message: 'Source error',
        details: {'index': 0, 'androidMediaFailure': failure.name});
    test('load classifies ${failure.name} and keeps the legacy player code',
        () async {
      final source =
          AudioSource.uri(Uri.parse('https://instance.example/videoplayback'));
      platform.loadError = platformError;
      await expectLater(
          player.setAudioSource(source),
          throwsA(isA<PlayerException>()
              .having((error) => error.code, 'legacy code', 0)
              .having((error) => error.androidMediaFailure, 'media failure',
                  failure)));
    });
    test('runtime reports ${failure.name} for the matched native error',
        () async {
      final source =
          AudioSource.uri(Uri.parse('https://instance.example/videoplayback'));
      await player.setAudioSource(source);
      final reported = player.errorStream.first;
      platform.player!.events.addError(platformError);
      platform.player!.events.add(
          platform.player!.event(errorCode: 0, errorMessage: 'Source error'));
      expect((await reported).androidMediaFailure, failure);
    });
  }

  for (final extension in ['webm', 'mpd', 'm3u8']) {
    test(
        'cache source metadata survives $extension serialization without headers',
        () async {
      const identity = <String, Object?>{
        'version': 1,
        'profileId': 'person',
        'sessionId': 'occurrence'
      };
      await player.setAudioSource(AudioSource.uri(
          Uri.parse('https://instance.example/media.$extension'),
          playbackCache: identity));
      final children = platform.player!.loadPayload!['children'] as List;
      expect(children.single['playbackCache'], identity);
      expect(children.single['headers'], isNull);
      expect(children.single.containsKey('mediaCompanions'), isFalse);
      expect(children.single.containsKey('podcast'), isFalse);
    });

    test('Android $extension receives companion scope outside HTTP headers',
        () async {
      const companions = {
        'origin': 'https://instance.example',
        'origins': ['https://media.example'],
      };
      const headers = {'Authorization': 'fixture'};
      final uri = Uri.parse('https://instance.example/media.$extension');
      await player.setAudioSource(
          AudioSource.uri(uri, headers: headers, mediaCompanions: companions));
      final source = (platform.player!.loadPayload!['children'] as List).single;
      expect(source['uri'], uri.toString());
      expect(source['headers'], headers);
      expect(source['mediaCompanions'], companions);
    });
  }

  test('extensionless Watch manifests keep the source kind and signed query',
      () async {
    const url = 'https://instance.example/manifest?check=%2f%41';
    const inline = '<MPD type="static"/>';
    const companions = {
      'origin': 'https://instance.example',
      'origins': ['https://media.example'],
    };
    final dash = DashAudioSource.network(url,
        inlineDashManifest: inline,
        preferredAudioLanguage: 'en',
        preferredAudioLabel: 'Original',
        preferredAudioAdaptationSetId: '33',
        mediaCompanions: companions);
    await player.setAudioSource(dash);
    Map<dynamic, dynamic> sentSource() =>
        (platform.player!.loadPayload!['children'] as List).single as Map;
    expect(dash.sourceUrl, url);
    expect(sentSource()['type'], 'dash');
    expect(sentSource()['uri'], url);
    expect(sentSource()['inlineDashManifest'], inline);
    expect(sentSource()['preferredAudioLanguage'], 'en');
    expect(sentSource()['preferredAudioLabel'], 'Original');
    expect(sentSource()['preferredAudioAdaptationSetId'], '33');
    expect(sentSource()['mediaCompanions'], companions);

    final hls = HlsAudioSource.network(url,
        preferredAudioLanguage: 'es', preferredAudioLabel: 'Spanish');
    await player.setAudioSource(hls);
    expect(hls.sourceUrl, url);
    expect(sentSource()['type'], 'hls');
    expect(sentSource()['uri'], url);
    expect(sentSource()['preferredAudioLanguage'], 'es');
    expect(sentSource()['preferredAudioLabel'], 'Spanish');
    expect(sentSource().containsKey('preferredAudioAdaptationSetId'), isFalse);
    expect(sentSource().containsKey('inlineDashManifest'), isFalse);
    expect(sentSource().containsKey('mediaCompanions'), isFalse);
  });

  test('native DASH selection is scoped to the active source', () async {
    expect(await player.getSelectedAudioAdaptationSetId(), isNull);
    await player.setAudioSource(
        DashAudioSource.network('https://instance.example/first.mpd'));
    final channel = MethodChannel(
        'com.ryanheise.just_audio.methods.${platform.player!.id}');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final pending = Completer<String?>();
    final called = Completer<void>();
    var hold = false;
    String? activeId;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'getSelectedAudioAdaptationSetId');
      if (hold) {
        called.complete();
        return await pending.future;
      }
      return activeId;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    expect(await player.getSelectedAudioAdaptationSetId(), isNull);
    activeId = '33';
    expect(await player.getSelectedAudioAdaptationSetId(), '33');
    hold = true;
    final selected = player.getSelectedAudioAdaptationSetId();
    await called.future;
    await player.setAudioSource(
        DashAudioSource.network('https://instance.example/next.mpd'));
    pending.complete('33');
    expect(await selected, isNull);
  });

  test('publisher podcast never inherits the previous media companion policy',
      () async {
    await player.setAudioSource(AudioSource.uri(
        Uri.parse('https://instance.example/previous.mp4'),
        mediaCompanions: const {
          'origin': 'https://instance.example',
          'origins': ['https://media.example'],
        }));
    await player.setAudioSource(
        PodcastAudioSource(Uri.parse('https://publisher.example/podcast.mp3')));
    final source = (platform.player!.loadPayload!['children'] as List).single;
    expect(source['podcast'], isTrue);
    expect(source.containsKey('mediaCompanions'), isFalse);
    expect(source['headers'], isNull);
  });

  for (final detail in [true, false, 'true', null]) {
    test(
        'media origin block is typed and does not request a backend retry: $detail',
        () async {
      platform.loadError = PlatformException(
        code: '0',
        message: 'Source error',
        details: {'index': 0, 'mediaOriginBlocked': detail},
      );
      await expectLater(
        player.setAudioSource(
            AudioSource.uri(Uri.parse('https://example.com/audio.webm'))),
        throwsA(isA<PlayerException>()
            .having((e) => e.backendRetryable, 'retryable', isFalse)
            .having((e) => e.mediaOriginBlocked, 'blocked', detail == true)),
      );
    });
    test('load exception preserves retry detail $detail', () async {
      platform.loadError = PlatformException(
        code: '0',
        message: 'Source error',
        details: {
          'index': 0,
          'backendRetryable': detail,
          'networkTransportFailure': detail
        },
      );
      await expectLater(
        player.setAudioSource(AudioSource.uri(
          Uri.parse('https://example.com/audio.webm'),
        )),
        throwsA(isA<PlayerException>()
            .having((error) => error.code, 'code', 0)
            .having((error) => error.index, 'index', 0)
            .having((error) => error.backendRetryable, 'backendRetryable',
                detail == true)
            .having((error) => error.networkTransportFailure,
                'networkTransportFailure', detail == true)),
      );
    });
  }

  test(
      'runtime errors emit once with native detail and clear it after recovery',
      () async {
    await player.setAudioSource(AudioSource.uri(
      Uri.parse('https://example.com/audio.webm'),
    ));
    final native = platform.player!;
    final errors = <PlayerException>[];
    final subscription = player.errorStream.listen(errors.add);
    final retryable = player.errorStream.first;
    native.events.addError(PlatformException(
      code: '0',
      message: 'Source error',
      details: {
        'index': 0,
        'backendRetryable': true,
        'networkTransportFailure': true
      },
    ));
    native.events.add(native.event(errorCode: 0, errorMessage: 'Source error'));
    final interrupted = await retryable;
    expect(interrupted.backendRetryable, isTrue);
    expect(interrupted.networkTransportFailure, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(errors, hasLength(1));

    await player.setAudioSource(AudioSource.uri(
      Uri.parse('https://example.com/recovered.webm'),
    ));
    final recovered = platform.player!;
    final unknown = player.errorStream.first;
    recovered.events
        .add(recovered.event(errorCode: 0, errorMessage: 'Source error'));
    final unrelated = await unknown;
    expect(unrelated.backendRetryable, isFalse);
    expect(unrelated.networkTransportFailure, isFalse);
    expect(errors, hasLength(2));
    await subscription.cancel();
  });

  test('runtime media origin classification follows only its matching event',
      () async {
    await player.setAudioSource(
        AudioSource.uri(Uri.parse('https://example.com/audio.webm')));
    final native = platform.player!;
    final result = player.errorStream.first;
    native.events.addError(PlatformException(
        code: '0',
        message: 'Source error',
        details: {'index': 0, 'mediaOriginBlocked': true}));
    native.events.add(native.event(errorCode: 0, errorMessage: 'Source error'));
    final error = await result;
    expect(error.mediaOriginBlocked, isTrue);
    expect(error.backendRetryable, isFalse);
    await player.setAudioSource(
        AudioSource.uri(Uri.parse('https://example.com/other.webm')));
    final unrelated = player.errorStream.first;
    platform.player!.events.add(
        platform.player!.event(errorCode: 0, errorMessage: 'Source error'));
    expect((await unrelated).mediaOriginBlocked, isFalse);
  });

  group('lazy Android equalizer', () {
    Map<String, Object?> parameters({double gain = 0}) => {
          'parameters': {
            'minDecibels': -12.0,
            'maxDecibels': 12.0,
            'bands': [
              {
                'index': 0,
                'lowerFrequency': 30.0,
                'upperFrequency': 150.0,
                'centerFrequency': 60.0,
                'gain': gain,
              },
            ],
          },
        };

    Future<MethodChannel> activate() async {
      await player.setAudioSource(AudioSource.uri(
        Uri.parse('https://example.com/audio.webm'),
      ));
      final sessionReady =
          player.androidAudioSessionIdStream.firstWhere((id) => id == 42);
      platform.player!.events.add(platform.player!.event(sessionId: 42));
      await sessionReady;
      final channel = MethodChannel(
          'com.ryanheise.just_audio.methods.${platform.player!.id}');
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      return channel;
    }

    test('ordinary loading does not reserve equalizer hardware', () async {
      await activate();
      expect(platform.initialEffects, isEmpty);
      expect(player.processingState, ProcessingState.ready);
      expect(platform.initializations, 1);
    });

    test('inactive equalizer calls never initialize a native decoder',
        () async {
      await expectLater(
          player.getAndroidEqualizerParameters(), throwsStateError);
      await expectLater(
          player.setAndroidEqualizerEnabled(false), throwsStateError);
      await expectLater(
          player.setAndroidEqualizerBandGain(0, 3), throwsStateError);
      expect(platform.initializations, 0);
    });

    test('commands use the current session and return confirmed band values',
        () async {
      final channel = await activate();
      var gain = 0.0;
      var enabled = false;
      final commands = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        expect(call.arguments['expectedSessionId'], 42);
        expect(call.arguments['lazyAndroidEqualizer'], isTrue);
        commands.add(call.method);
        switch (call.method) {
          case 'androidEqualizerGetParameters':
            return parameters(gain: gain);
          case 'audioEffectSetEnabled':
            expect(call.arguments['type'], 'AndroidEqualizer');
            enabled = call.arguments['enabled'] as bool;
          case 'androidEqualizerBandSetGain':
            expect(call.arguments['bandIndex'], 0);
            gain = (call.arguments['gain'] as num).toDouble();
        }
        return <String, Object?>{};
      });
      final initial =
          await player.getAndroidEqualizerParameters(expectedSessionId: 42);
      expect(initial.minDecibels, -12);
      expect(initial.bands.single.centerFrequency, 60);
      await player.setAndroidEqualizerEnabled(true, expectedSessionId: 42);
      await player.setAndroidEqualizerBandGain(0, 4, expectedSessionId: 42);
      expect(enabled, isTrue);
      expect(
          (await player.getAndroidEqualizerParameters(expectedSessionId: 42))
              .bands
              .single
              .gain,
          4);
      await player.setAndroidEqualizerBandGain(0, 0, expectedSessionId: 42);
      await player.setAndroidEqualizerEnabled(false, expectedSessionId: 42);
      expect(gain, 0);
      expect(enabled, isFalse);
      expect(commands.where((call) => call == 'androidEqualizerBandSetGain'),
          hasLength(2));
      expect(platform.initializations, 1);
      expect(player.processingState, ProcessingState.ready);
    });

    for (final command in ['read', 'enable', 'gain']) {
      test('$command survives ordinary playback updates in the same session',
          () async {
        final channel = await activate();
        final dispatched = Completer<void>();
        final response = Completer<Object?>();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) {
          expect(call.arguments['expectedSessionId'], 42);
          expect(
              call.method,
              {
                'read': 'androidEqualizerGetParameters',
                'enable': 'audioEffectSetEnabled',
                'gain': 'androidEqualizerBandSetGain',
              }[command]);
          dispatched.complete();
          return response.future;
        });
        final Future<void> pending = switch (command) {
          'read' => player
              .getAndroidEqualizerParameters(expectedSessionId: 42)
              .then((value) => expect(value.bands.single.gain, 4)),
          'enable' =>
            player.setAndroidEqualizerEnabled(true, expectedSessionId: 42),
          _ => player.setAndroidEqualizerBandGain(0, 4, expectedSessionId: 42),
        };
        final checked = expectLater(pending, completes);
        await dispatched.future;
        const position = Duration(seconds: 4);
        final updated = player.playbackEventStream
            .firstWhere((event) => event.updatePosition == position);
        platform.player!.events
            .add(platform.player!.event(sessionId: 42, position: position));
        await updated;
        response.complete(command == 'read' ? parameters(gain: 4) : {});
        await checked;
        expect(player.androidAudioSessionId, 42);
        expect(player.processingState, ProcessingState.ready);
        expect(platform.initializations, 1);
      });
    }

    test('unsupported effects do not emit playback errors or poison loading',
        () async {
      final channel = await activate();
      final playbackErrors = <PlayerException>[];
      final subscription = player.errorStream.listen(playbackErrors.add);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              channel,
              (_) async => throw PlatformException(
                  code: 'audio_effect_unavailable',
                  message: 'No equalizer on this device'));
      await expectLater(player.getAndroidEqualizerParameters(),
          throwsA(isA<PlatformException>()));
      await expectLater(player.setAndroidEqualizerEnabled(true),
          throwsA(isA<PlatformException>()));
      expect(player.processingState, ProcessingState.ready);
      expect(playbackErrors, isEmpty);
      await player.setAudioSource(AudioSource.uri(
        Uri.parse('https://example.com/next.webm'),
      ));
      expect(player.processingState, ProcessingState.ready);
      expect(playbackErrors, isEmpty);
      await subscription.cancel();
    });

    test('missing plugin and failed setters report their actual failure',
        () async {
      final channel = await activate();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              channel, (_) async => throw MissingPluginException());
      await expectLater(player.getAndroidEqualizerParameters(),
          throwsA(isA<MissingPluginException>()));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              channel,
              (_) async => throw PlatformException(
                  code: 'audio_effect_unavailable',
                  message: 'Device rejected gain'));
      await expectLater(player.setAndroidEqualizerBandGain(0, 3),
          throwsA(isA<PlatformException>()));
      expect(player.processingState, ProcessingState.ready);
    });

    test('invalid and stale commands never reach the native session', () async {
      final channel = await activate();
      var calls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async {
        calls++;
        return parameters();
      });
      await expectLater(
          player.getAndroidEqualizerParameters(expectedSessionId: 41),
          throwsStateError);
      await expectLater(
          player.setAndroidEqualizerEnabled(true, expectedSessionId: 41),
          throwsStateError);
      await expectLater(
          player.setAndroidEqualizerBandGain(0, 3, expectedSessionId: 41),
          throwsStateError);
      for (final gain in [
        double.nan,
        double.infinity,
        double.negativeInfinity
      ]) {
        await expectLater(
            player.setAndroidEqualizerBandGain(0, gain), throwsArgumentError);
      }
      await expectLater(
          player.setAndroidEqualizerBandGain(-1, 0), throwsArgumentError);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await expectLater(
          player.getAndroidEqualizerParameters(), throwsUnsupportedError);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await player.dispose();
      await expectLater(
          player.getAndroidEqualizerParameters(), throwsStateError);
      expect(calls, 0);
      expect(platform.initializations, 1);
    });

    for (final action in [
      'session change',
      'stop',
      'dispose',
      'replace source'
    ]) {
      test('rejects an equalizer response completed after $action', () async {
        final channel = await activate();
        final dispatched = Completer<void>();
        final response = Completer<Object?>();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (_) {
          dispatched.complete();
          return response.future;
        });
        final pending =
            player.getAndroidEqualizerParameters(expectedSessionId: 42);
        await dispatched.future;
        switch (action) {
          case 'session change':
            final changed =
                player.androidAudioSessionIdStream.firstWhere((id) => id == 43);
            platform.player!.events.add(platform.player!.event(sessionId: 43));
            await changed;
          case 'stop':
            await player.stop();
          case 'dispose':
            await player.dispose();
          case 'replace source':
            await player.setAudioSource(AudioSource.uri(
              Uri.parse('https://example.com/replacement.webm'),
            ));
        }
        response.complete(parameters());
        await expectLater(pending, throwsStateError);
      });
    }

    test('malformed device capabilities are rejected', () async {
      final channel = await activate();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              channel,
              (_) async => {
                    'parameters': {
                      'minDecibels': 0.0,
                      'maxDecibels': 0.0,
                      'bands': <Object?>[],
                    }
                  });
      await expectLater(
          player.getAndroidEqualizerParameters(), throwsStateError);
      expect(player.processingState, ProcessingState.ready);
    });
  });

  group('native playback progress', () {
    Map<String, Object?> observation() => {
          'positionMillis': 1250,
          'bufferedPositionMillis': 7500,
          'durationMillis': 30000,
          'sampledAtMillis': 123456,
          'sourceRevision': 7,
          'playWhenReady': true,
          'isPlaying': false,
          'processingState': ProcessingState.buffering.index,
          'suppressionReason': 1,
          'seekPending': true,
          'hasError': true,
        };

    Future<MethodChannel> activate() async {
      await player.setAudioSource(AudioSource.uri(
        Uri.parse('https://example.com/audio.webm'),
      ));
      final channel = MethodChannel(
          'com.ryanheise.just_audio.methods.${platform.player!.id}');
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      return channel;
    }

    void respond(MethodChannel channel, Future<Object?> Function() response) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) {
        expect(call.method, 'getPlaybackProgress');
        expect(call.arguments, isNull);
        return response();
      });
    }

    test('inactive observation never initializes a native decoder', () async {
      expect(await player.getNativePlaybackProgress(), isNull);
      expect(platform.player, isNull);
    });

    test('returns actual native values independently of Dart position',
        () async {
      final channel = await activate();
      respond(channel, () async => observation());
      expect(player.position, Duration.zero);
      final result = (await player.getNativePlaybackProgress())!;
      expect(result.position, const Duration(milliseconds: 1250));
      expect(result.bufferedPosition, const Duration(milliseconds: 7500));
      expect(result.duration, const Duration(seconds: 30));
      expect(result.sampledAtMillis, 123456);
      expect(result.sourceRevision, 7);
      expect(result.playWhenReady, isTrue);
      expect(result.isPlaying, isFalse);
      expect(result.processingState, ProcessingState.buffering);
      expect(result.suppressionReason, 1);
      expect(result.seekPending, isTrue);
      expect(result.hasError, isTrue);
      expect(player.position, Duration.zero);
    });

    test('unknown duration is preserved', () async {
      final channel = await activate();
      respond(channel, () async => observation()..['durationMillis'] = null);
      expect((await player.getNativePlaybackProgress())!.duration, isNull);
    });

    test('unsupported platform never invokes the native channel', () async {
      final channel = await activate();
      var calls = 0;
      respond(channel, () async {
        calls++;
        return observation();
      });
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(await player.getNativePlaybackProgress(), isNull);
      expect(calls, 0);
    });

    test('missing native capability returns no observation', () async {
      final channel = await activate();
      respond(channel, () async => throw MissingPluginException());
      expect(await player.getNativePlaybackProgress(), isNull);
    });

    test('null native player returns no observation', () async {
      final channel = await activate();
      respond(channel, () async => null);
      expect(await player.getNativePlaybackProgress(), isNull);
    });

    for (final invalid in <String, Object?>{
      'positionMillis': -1,
      'bufferedPositionMillis': '7500',
      'durationMillis': -1,
      'sampledAtMillis': null,
      'sourceRevision': -1,
      'playWhenReady': 'true',
      'isPlaying': null,
      'processingState': ProcessingState.values.length,
      'suppressionReason': -1,
      'seekPending': 0,
      'hasError': null,
    }.entries) {
      test('rejects malformed ${invalid.key}', () async {
        final channel = await activate();
        respond(
            channel, () async => observation()..[invalid.key] = invalid.value);
        expect(await player.getNativePlaybackProgress(), isNull);
      });
    }

    for (final action in ['stop', 'dispose', 'replace source']) {
      test('rejects observation completed after $action', () async {
        final channel = await activate();
        final dispatched = Completer<void>();
        final response = Completer<Object?>();
        respond(channel, () {
          dispatched.complete();
          return response.future;
        });
        final pending = player.getNativePlaybackProgress();
        await dispatched.future;
        switch (action) {
          case 'stop':
            await player.stop();
          case 'dispose':
            await player.dispose();
          case 'replace source':
            await player.setAudioSource(AudioSource.uri(
              Uri.parse('https://example.com/replacement.webm'),
            ));
        }
        response.complete(observation());
        expect(await pending, isNull);
      });
    }
  });
}
