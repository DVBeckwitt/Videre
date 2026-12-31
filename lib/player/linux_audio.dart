import 'dart:async';
import 'dart:io';

import 'package:audio_service_mpris/audio_service_mpris.dart';
import 'package:audio_service_platform_interface/audio_service_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart' show CancellableAudioLoad;
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart'
    as audio;
import 'package:logging/logging.dart';
import 'package:media_kit/media_kit.dart';

import '../network/linux_media_route.dart';

void initializeLinuxAudio() {
  if (!Platform.isLinux) return;
  audio.JustAudioPlatform.instance = LinuxAudioPlatform();
  AudioServicePlatform.instance = _LinuxAudioService();
}

// A session bus is optional, particularly on headless Linux desktops.
class _LinuxAudioService extends AudioServiceMpris {
  bool _connected = false;

  @override
  Future<void> configure(ConfigureRequest request) async {
    try {
      await super.configure(request);
      _connected = true;
    } on Exception catch (error) {
      Logger('LinuxAudio')
          .warning('Desktop media controls unavailable (${error.runtimeType})');
    }
  }

  @override
  Future<void> setState(SetStateRequest request) async {
    if (_connected) await super.setState(request);
  }

  @override
  Future<void> setMediaItem(SetMediaItemRequest request) async {
    if (_connected) await super.setMediaItem(request);
  }

  @override
  Future<void> stopService(StopServiceRequest request) async {
    if (_connected) await super.stopService(request);
  }
}

typedef _PlayerFactory = Player Function(PlayerConfiguration configuration);

class LinuxAudioPlatform extends audio.JustAudioPlatform {
  LinuxAudioPlatform({Player Function(PlayerConfiguration)? createPlayer})
      : _createPlayer =
            createPlayer ?? ((config) => Player(configuration: config));

  final _PlayerFactory _createPlayer;
  final _players = <String, _LinuxDecoder>{};

  @override
  Future<audio.AudioPlayerPlatform> init(audio.InitRequest request) async {
    if (_players.containsKey(request.id)) {
      throw StateError('Audio decoder already initialized');
    }
    return _players[request.id] = _LinuxDecoder(request.id, _createPlayer);
  }

  @override
  Future<audio.DisposePlayerResponse> disposePlayer(
      audio.DisposePlayerRequest request) async {
    await _players.remove(request.id)?.close();
    return audio.DisposePlayerResponse();
  }

  @override
  Future<audio.DisposeAllPlayersResponse> disposeAllPlayers(
      audio.DisposeAllPlayersRequest request) async {
    final current = _players.values.toList();
    _players.clear();
    await Future.wait(current.map((player) => player.close()));
    return audio.DisposeAllPlayersResponse();
  }
}

class _LinuxDecoder extends audio.AudioPlayerPlatform
    implements CancellableAudioLoad {
  _LinuxDecoder(super.id, this._createPlayer);

  final _PlayerFactory _createPlayer;
  final _events = StreamController<audio.PlaybackEventMessage>.broadcast();
  final _subscriptions = <StreamSubscription<dynamic>>[];
  int _revision = 0;
  bool _closed = false;
  bool _playing = false;
  double _volume = 1;
  double _speed = 1;
  double _pitch = 1;
  Player? _player;
  LinuxMediaRoute? _route;
  Completer<PlatformException?>? _opening;
  Duration _start = Duration.zero;
  Duration? _end;
  Duration _position = Duration.zero;
  Duration _buffer = Duration.zero;
  Duration? _duration;
  audio.ProcessingStateMessage _state = audio.ProcessingStateMessage.idle;

  @override
  Stream<audio.PlaybackEventMessage> get playbackEventMessageStream =>
      _events.stream;

  Duration _relative(Duration absolute) {
    final value = absolute - _start;
    if (value.isNegative) return Duration.zero;
    final duration = _duration;
    return duration != null && value > duration ? duration : value;
  }

  void _publish([PlatformException? error]) {
    if (_closed) return;
    _events.add(audio.PlaybackEventMessage(
        processingState: _state,
        updateTime: DateTime.now(),
        updatePosition: _position,
        bufferedPosition: _buffer,
        duration: _duration,
        icyMetadata: null,
        currentIndex: 0,
        androidAudioSessionId: null,
        errorCode: error == null ? null : int.parse(error.code),
        errorMessage: error?.message));
  }

  PlatformException _failure() {
    final retry = _route?.isRetryableFailure() == true;
    return PlatformException(
        code: retry ? '2002' : '1',
        message: 'Audio source unavailable',
        details: {
          'index': 0,
          'backendRetryable': retry,
          'renditionUnplayable': _route == null
        });
  }

  void _listen(Player player, Completer<PlatformException?> ready) {
    bool current() => !_closed && identical(_player, player);
    bool active() =>
        current() &&
        _opening == null &&
        _state != audio.ProcessingStateMessage.idle;
    void fail() {
      if (!current()) return;
      final error = _failure();
      if (!ready.isCompleted) {
        ready.complete(error);
      } else if (active()) {
        _events.addError(error);
        _state = audio.ProcessingStateMessage.idle;
        _publish(error);
      }
    }

    final stream = player.stream;
    _subscriptions.addAll([
      stream.audioParams.listen((params) {
        if (current() && !ready.isCompleted && params.sampleRate != null) {
          ready.complete(null);
        }
      }),
      stream.duration.listen((value) {
        if (!current() || value <= Duration.zero) return;
        final end = _end;
        _duration = (end != null && end < value ? end : value) - _start;
        if (active()) _publish();
      }),
      stream.position.listen((value) {
        if (!active()) return;
        _position = _relative(value);
        _publish();
      }),
      stream.buffer.listen((value) {
        if (!current()) return;
        _buffer = _relative(value);
        if (active()) _publish();
      }),
      stream.buffering.listen((value) {
        if (!active() || _state == audio.ProcessingStateMessage.completed) {
          return;
        }
        _state = value
            ? audio.ProcessingStateMessage.buffering
            : audio.ProcessingStateMessage.ready;
        _publish();
      }),
      stream.completed.listen((value) {
        if (!value || !current()) return;
        if (!ready.isCompleted || _route?.isRetryableFailure() == true) {
          fail();
          return;
        }
        if (!active()) return;
        _state = audio.ProcessingStateMessage.completed;
        _position = _duration ?? _position;
        _publish();
      }),
      stream.error.listen((_) => fail()),
    ]);
  }

  @override
  void cancelPendingAudioLoad() {
    final opening = _opening;
    if (opening != null && !opening.isCompleted) {
      opening.complete(PlatformException(code: 'abort'));
    }
  }

  Future<void> _release() async {
    cancelPendingAudioLoad();
    _opening = null;
    final player = _player;
    final route = _route;
    _player = null;
    _route = null;
    final cancelling = _subscriptions.map((s) => s.cancel()).toList();
    _subscriptions.clear();
    await Future.wait([
      ...cancelling,
      if (route != null) route.close(),
      if (player != null) player.dispose()
    ]);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _release();
    await _events.close();
  }

  @override
  Future<audio.LoadResponse> load(audio.LoadRequest request) async {
    final revision = ++_revision;
    bool current() => !_closed && _revision == revision;
    void check() {
      if (!current()) throw PlatformException(code: 'abort');
    }

    await _release();
    check();
    // Videre owns the queue and supplies one admitted occurrence per decoder.
    final source = request.audioSourceMessage;
    final entry = source is audio.ConcatenatingAudioSourceMessage
        ? source.children.singleOrNull
        : source;
    final clip = entry is audio.ClippingAudioSourceMessage ? entry : null;
    final file = clip?.child ?? entry;
    if (file is! audio.ProgressiveAudioSourceMessage) {
      throw PlatformException(
          code: '1',
          message: 'Unsupported audio source',
          details: {'renditionUnplayable': true});
    }
    _start = clip?.start ?? Duration.zero;
    _end = clip?.end;
    _duration = _end == null ? null : _end! - _start;
    _buffer = Duration.zero;
    _position = request.initialPosition ?? Duration.zero;
    _state = audio.ProcessingStateMessage.loading;
    _publish();
    try {
      final ready = _opening = Completer<PlatformException?>();
      final uri = Uri.parse(file.uri);
      final local = uri.scheme == 'file';
      if (local) {
        if (uri.authority.isNotEmpty ||
            !uri.hasAbsolutePath ||
            uri.hasQuery ||
            uri.hasFragment ||
            uri.toFilePath().contains(RegExp(r'[\r\n\x00]'))) {
          throw const FormatException('Invalid device file');
        }
      } else {
        final relay = await LinuxMediaRoute.open(
            uri: uri,
            headers: file.headers,
            isCurrent: current,
            podcast: file.toMap()['podcast'] == true);
        if (!current()) await relay.close();
        check();
        _route = relay;
      }
      final player = _player = _createPlayer(PlayerConfiguration(
          pitch: true,
          title: 'Videre',
          protocolWhitelist: local ? const ['file'] : const ['http', 'tcp']));
      _listen(player, ready);
      final media = Media((_route?.uri ?? uri).toString(),
          start: clip?.start, end: clip?.end);
      await _openProgressive(player, media);
      check();
      // A paused video-only file can yield neither audio parameters nor an error.
      final error = await ready.future
          .timeout(const Duration(seconds: 30), onTimeout: _failure);
      check();
      if (error != null) throw error;
      await player.setVolume(_volume * 100);
      await player.setRate(_speed);
      await player.setPitch(_pitch);
      if (_position != Duration.zero) await player.seek(_start + _position);
      check();
      _opening = null;
      _state = audio.ProcessingStateMessage.ready;
      _publish();
      if (_playing) await player.play();
      return audio.LoadResponse(duration: _duration);
    } catch (error) {
      check();
      final failure = error is PlatformException ? error : _failure();
      await _release();
      check();
      throw failure;
    }
  }

  @override
  Future<audio.PlayResponse> play(audio.PlayRequest request) async {
    _playing = true;
    if (_opening == null) await _player?.play();
    return audio.PlayResponse();
  }

  @override
  Future<audio.PauseResponse> pause(audio.PauseRequest request) async {
    _playing = false;
    await _player?.pause();
    return audio.PauseResponse();
  }

  @override
  Future<audio.SeekResponse> seek(audio.SeekRequest request) async {
    final position = request.position;
    if (position != null) {
      _position = position;
      if (_opening == null && _player != null) {
        await _player!.seek(_start + position);
        _state = audio.ProcessingStateMessage.ready;
        _publish();
      }
    }
    return audio.SeekResponse();
  }

  @override
  Future<audio.SetSpeedResponse> setSpeed(audio.SetSpeedRequest request) async {
    _speed = request.speed;
    await _player?.setRate(_speed);
    return audio.SetSpeedResponse();
  }

  @override
  Future<audio.SetPitchResponse> setPitch(audio.SetPitchRequest request) async {
    _pitch = request.pitch;
    await _player?.setPitch(_pitch);
    return audio.SetPitchResponse();
  }

  @override
  Future<audio.SetVolumeResponse> setVolume(
      audio.SetVolumeRequest request) async {
    _volume = request.volume;
    await _player?.setVolume(_volume * 100);
    return audio.SetVolumeResponse();
  }

  @override
  Future<audio.SetLoopModeResponse> setLoopMode(
      audio.SetLoopModeRequest request) async {
    if (request.loopMode != audio.LoopModeMessage.off) {
      throw UnsupportedError('Repeat is managed by the Videre queue');
    }
    return audio.SetLoopModeResponse();
  }

  @override
  Future<audio.SetShuffleModeResponse> setShuffleMode(
      audio.SetShuffleModeRequest request) async {
    if (request.shuffleMode != audio.ShuffleModeMessage.none) {
      throw UnsupportedError('Shuffle is managed by the Videre queue');
    }
    return audio.SetShuffleModeResponse();
  }
}

// Open one file directly. Never interpret a filename as an external playlist.
Future<void> _openProgressive(Player player, Media media) async {
  final native = player.platform;
  if (native is! NativePlayer) {
    await player.open(media, play: false);
    return;
  }
  final protocols = native.configuration.protocolWhitelist.join(',');
  final options = {
    'vid': 'no',
    'sid': 'no',
    'sub-auto': 'no',
    'audio-file-auto': 'no',
    'autoload-files': 'no',
    'ytdl': 'no',
    'access-references': 'no',
    'cache-on-disk': 'no',
    'demuxer': 'lavf',
    'demuxer-lavf-o':
        'protocol_whitelist=[$protocols],format_whitelist=[aac,ac3,aiff,ape,asf,caf,eac3,flac,matroska,webm,mov,mp3,mp4,m4a,ogg,opus,wav,wavpack,wv,mpeg,mpegts]',
  };
  for (final entry in options.entries) {
    await native.setProperty(entry.key, entry.value);
  }
  native.current = [media];
  await native.command(['loadfile', media.uri, 'replace']);
}
