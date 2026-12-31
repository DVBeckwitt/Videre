import 'dart:async';
import 'dart:io';

import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/linux_audio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart'
    show JustAudioPlatform;
import 'package:media_kit/media_kit.dart' as kit;

class _Output extends kit.PlatformPlayer {
  _Output(kit.PlayerConfiguration configuration, this.onOpen)
      : super(configuration: configuration);

  final void Function(_Output) onOpen;
  late kit.Media media;
  final seeks = <Duration>[];
  bool playing = false;
  double volume = 0;
  double speed = 0;
  double pitch = 0;
  bool released = false;

  @override
  Future<void> open(kit.Playable playable, {bool play = true}) async {
    media = playable as kit.Media;
    playing = play;
    onOpen(this);
  }

  void ready() {
    durationController.add(const Duration(minutes: 3));
    audioParamsController.add(const kit.AudioParams(sampleRate: 48000));
  }

  void fail() => errorController.add('Failed to open test audio');

  void finish() => completedController.add(true);

  @override
  Future<void> setVolume(double volume) async => this.volume = volume;
  @override
  Future<void> setRate(double rate) async => speed = rate;
  @override
  Future<void> setPitch(double pitch) async => this.pitch = pitch;
  @override
  Future<void> seek(Duration duration) async {
    seeks.add(duration);
    positionController.add(duration);
  }

  @override
  Future<void> play() async => playing = true;
  @override
  Future<void> pause() async => playing = false;
  @override
  Future<void> dispose() async {
    released = true;
    await super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<_Output> outputs;
  late AudioPlayer player;
  late void Function(_Output) open;
  final file = Directory.systemTemp.uri.resolve('example recording.flac');

  setUp(() async {
    outputs = [];
    open = (output) => output.ready();
    final original = JustAudioPlatform.instance;
    JustAudioPlatform.instance = LinuxAudioPlatform(createPlayer: (config) {
      final output = _Output(config, open);
      outputs.add(output);
      return kit.Player(platformPlayer: output);
    });
    player = AudioPlayer(
        useProxyForRequestHeaders: false,
        handleAudioSessionActivation: false,
        handleInterruptions: false);
    addTearDown(() async {
      await player.dispose();
      JustAudioPlatform.instance = original;
    });
  });

  test('desktop decoder preserves clip bounds, seeks, volume, and controls',
      () async {
    await player.setVolume(.3);
    await player.setPitch(1.1);
    await player.setSpeed(.9);
    final length = await player.setAudioSource(
        ClippingAudioSource(
            child: ProgressiveAudioSource(file),
            start: const Duration(seconds: 35),
            end: const Duration(seconds: 95)),
        initialPosition: const Duration(seconds: 2));
    final output = outputs.single;
    expect(output.configuration.protocolWhitelist, ['file']);
    expect(output.media.start, const Duration(seconds: 35));
    expect(output.media.end, const Duration(seconds: 95));
    expect(length, const Duration(minutes: 1));
    expect(output.playing, isFalse);
    expect(output.volume, 30);
    expect(output.pitch, 1.1);
    expect(output.speed, .9);
    await player.play();
    expect(output.playing, isTrue);
    await player.seek(const Duration(seconds: 10));
    expect(output.seeks,
        [const Duration(seconds: 37), const Duration(seconds: 45)]);
    await player.pause();
    expect(output.playing, isFalse);
  });

  test('decoder errors release the failed file and allow the next rendition',
      () async {
    open = (output) => output.fail();
    await expectLater(
        player.setAudioSource(ProgressiveAudioSource(file)),
        throwsA(isA<PlayerException>().having(
            (error) => error.renditionUnplayable, 'unplayable file', isTrue)));
    expect(outputs.single.released, isTrue);
    open = (output) => output.ready();
    await player.setAudioSource(ProgressiveAudioSource(file));
    expect(player.processingState, ProcessingState.ready);
    expect(outputs, hasLength(2));
  });

  test('an empty file ending before audio is ready releases its decoder',
      () async {
    open = (output) => output.finish();
    await expectLater(
        player.setAudioSource(ProgressiveAudioSource(file)),
        throwsA(isA<PlayerException>().having(
            (error) => error.renditionUnplayable, 'unplayable file', isTrue)));
    expect(outputs.single.released, isTrue);
  });

  test('network playback only passes an opaque loopback URI to the decoder',
      () async {
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    await player.setAudioSource(ProgressiveAudioSource(
        Uri.parse('https://instance.example/audio?source=test'),
        headers: const {'X-Access': 'fixture'}));
    final output = outputs.single;
    expect(output.configuration.protocolWhitelist, ['http', 'tcp']);
    expect(output.media.httpHeaders, isNull);
    final routed = Uri.parse(output.media.uri);
    expect(routed.host, InternetAddress.loopbackIPv4.address);
    expect(routed.hasQuery, isFalse);
    expect(routed.path, endsWith('/media'));
    await player.stop();
    expect(output.released, isTrue);
  });

  test('external playlists are never handed to a Linux decoder', () async {
    await expectLater(
        player.setAudioSource(HlsAudioSource(
            Uri.parse('https://instance.example/playlist.m3u8'))),
        throwsA(isA<PlayerException>()));
    expect(outputs, isEmpty);
  });

  test('replacing a pending open retires the old decoder', () async {
    final pending = Completer<void>();
    open = (_) => pending.complete();
    final earlier = expectLater(
        player.setAudioSource(ProgressiveAudioSource(file)),
        throwsA(isA<PlayerInterruptedException>()));
    await pending.future;
    open = (output) => output.ready();
    await player.setAudioSource(ProgressiveAudioSource(file));
    await earlier;
    expect(outputs.first.released, isTrue);
    expect(outputs.last.released, isFalse);
  });
}
