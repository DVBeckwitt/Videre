import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart' as kit;
import 'package:media_kit_video/media_kit_video.dart' as video;

import '../configuration/better_player_buffering_configuration.dart';
import 'video_player_platform_interface.dart';

typedef _MediaRoute = ({
  Uri uri,
  Future<void> Function() close,
  bool Function() isRetryableFailure,
});

/// Each River texture ID owns one view. Replacing a source retires both
/// the decoder and its transport, so late events cannot reach the new load.
class LinuxVideoPlayer extends VideoPlayerPlatform {
  LinuxVideoPlayer({this.playerFactory});

  final kit.Player Function(kit.PlayerConfiguration)? playerFactory;

  /// Only the application has the profile, proxy and media origin policy.
  /// libmpv receives a loopback URL and no instance credentials.
  static Future<_MediaRoute> Function(
      Uri uri,
      Map<String, String> headers,
      bool Function() isCurrent,
      String? inlineManifest,
      bool podcast)? openMedia;

  final _views = <int, _View>{};
  int _nextId = 0;

  @override
  Future<void> init() async {
    await Future.wait(_views.keys.toList().map(dispose));
  }

  @override
  Future<int> create({
    BetterPlayerBufferingConfiguration? bufferingConfiguration,
  }) async {
    final id = ++_nextId;
    _views[id] = _View();
    return id;
  }

  @override
  Future<void> dispose(int? textureId) async {
    await _views.remove(textureId)?.dispose();
  }

  @override
  Stream<VideoEvent> videoEventsFor(int? textureId) =>
      _views[textureId]!.events.stream;

  @override
  Widget buildView(int? textureId) {
    final view = _views[textureId];
    if (view == null) return const SizedBox.shrink();
    return ValueListenableBuilder<video.VideoController?>(
      valueListenable: view.controller,
      builder: (_, controller, __) => controller == null
          ? const SizedBox.shrink()
          : video.Video(
              key: ObjectKey(controller),
              controller: controller,
              controls: null,
              wakelock: false,
              pauseUponEnteringBackgroundMode: false,
            ),
    );
  }

  @override
  Future<void> setDataSource(int? textureId, DataSource dataSource) async {
    final view = _views[textureId];
    if (view == null) return;
    final previous = view.load;
    final load = _Load(view, dataSource);
    view.load = load;
    view.controller.value = null;
    try {
      await previous?.close();
      if (!load.current) return;
      await load.open(playerFactory);
    } catch (_) {
      load.fail();
    }
  }

  kit.Player? _player(int? id) => _views[id]?.load?.player;

  @override
  Future<void> play(int? textureId) async => _player(textureId)?.play();

  @override
  Future<void> pause(int? textureId) async => _player(textureId)?.pause();

  @override
  Future<Duration> getPosition(int? textureId) async =>
      _player(textureId)?.state.position ?? Duration.zero;

  @override
  Future<DateTime?> getAbsolutePosition(int? textureId) async => null;

  @override
  Future<void> seekTo(int? textureId, Duration? position) async {
    if (position != null) await _player(textureId)?.seek(position);
  }

  @override
  Future<void> setLooping(int? textureId, bool looping) async {
    final view = _views[textureId];
    if (view == null) return;
    view.loop = looping ? kit.PlaylistMode.single : kit.PlaylistMode.none;
    await view.load?.player?.setPlaylistMode(view.loop);
  }

  @override
  Future<void> setVolume(int? textureId, double volume) async {
    final view = _views[textureId];
    if (view == null) return;
    view.volume = volume.clamp(0.0, 1.0) * 100;
    if (view.load?.source.videoOnly != true) {
      await view.load?.player?.setVolume(view.volume);
    }
  }

  @override
  Future<void> setSpeed(int? textureId, double speed) async =>
      _player(textureId)?.setRate(speed);

  @override
  Future<void> setPitch(int? textureId, double pitch) async {
    final view = _views[textureId];
    if (view == null) return;
    view.pitch = pitch;
    await view.load?.player?.setPitch(pitch);
  }

  @override
  Future<void> setTrackParameters(
      int? textureId, int? width, int? height, int? bitrate) async {
    final player = _player(textureId);
    if (player == null) return;
    if (height == null || height <= 0) {
      await player.setVideoTrack(kit.VideoTrack.auto());
      return;
    }
    final tracks =
        player.state.tracks.video.where((track) => track.h == height);
    final match =
        tracks.where((track) => track.bitrate == bitrate).firstOrNull ??
            tracks.firstOrNull;
    if (match != null) await player.setVideoTrack(match);
  }

  List<kit.AudioTrack> _audioTracks(kit.Player player) =>
      player.state.tracks.audio
          .where((track) => track.id != 'auto' && track.id != 'no')
          .toList();

  @override
  Future<Map<Object?, Object?>?> getSelectedAudioTrack(int? textureId) async {
    final player = _player(textureId);
    if (player == null) return null;
    final index = _audioTracks(player).indexOf(player.state.track.audio);
    return index < 0 ? null : {'index': index};
  }

  @override
  Future<void> setAudioTrack(int? textureId, String? name, int? index) async {
    await confirmAudioTrack(textureId, name, index);
  }

  @override
  Future<bool> confirmAudioTrack(int? textureId, String? name, int? index,
      {String? adaptationSetId, String? language, bool isDash = false}) async {
    final player = _player(textureId);
    if (player == null || _views[textureId]?.load?.source.videoOnly == true) {
      return false;
    }
    final tracks = _audioTracks(player);
    final selected = tracks
            .where((track) => name != null && track.title == name)
            .singleOrNull ??
        tracks
            .where((track) => language != null && track.language == language)
            .singleOrNull ??
        (index == null || index < 0 ? null : tracks.elementAtOrNull(index));
    if (selected == null) return false;
    await player.setAudioTrack(selected);
    return identical(player, _player(textureId)) &&
        player.state.track.audio == selected;
  }

  @override
  Future<bool> isPictureInPictureEnabled(int? textureId) async => false;

  @override
  Future<void> setMixWithOthers(int? textureId, bool mixWithOthers) async {}

  @override
  Future<void> clearCache() async {}
}

class _View {
  final events = StreamController<VideoEvent>.broadcast();
  final controller = ValueNotifier<video.VideoController?>(null);
  _Load? load;
  double volume = 100;
  double pitch = 1;
  kit.PlaylistMode loop = kit.PlaylistMode.none;

  Future<void> dispose() async {
    final active = load;
    load = null;
    controller.dispose();
    await Future.wait([events.close(), if (active != null) active.close()]);
  }
}

class _Load {
  _Load(this.view, this.source);

  final _View view;
  final DataSource source;
  kit.Player? player;
  _MediaRoute? _route;
  Timer? _opening;
  bool _initialized = false;
  bool _failed = false;
  bool get current => identical(view.load, this) && !_failed;

  Future<void> close() async {
    _opening?.cancel();
    final active = player;
    player = null;
    final route = _route;
    _route = null;
    await Future.wait([
      if (route != null) route.close(),
      if (active != null) active.dispose(),
    ]);
  }

  void fail() {
    if (!current) return;
    _failed = true;
    final retry = _route?.isRetryableFailure() == true;
    view.events.addError(PlatformException(
      code: 'VideoError',
      message: 'Could not play the selected video.',
      details: {
        'key': source.key,
        'positionMs': player?.state.position.inMilliseconds,
        'backendRetryable': retry,
        'instanceRetryable': retry,
      },
    ));
    view.controller.value = null;
    unawaited(close());
  }

  Future<String?> _resolveSource() async {
    if (source.licenseUrl != null ||
        source.clearKey != null ||
        source.certificateUrl != null ||
        source.mediaCompanions != null ||
        source.adoptPaused ||
        source.pausedPlaybackToken != null) {
      throw UnsupportedError('Unsupported Linux media source');
    }
    if (source.sourceType == DataSourceType.asset) {
      final package = source.package;
      final prefix = package == null ? '' : 'packages/$package/';
      return 'asset:///$prefix${source.asset!}';
    }
    final uri = Uri.parse(source.uri!);
    if (source.sourceType == DataSourceType.file ||
        source.playbackCache?['download'] is Map) {
      if (uri.scheme != 'file' ||
          uri.authority.isNotEmpty ||
          !uri.hasAbsolutePath ||
          uri.hasQuery ||
          uri.hasFragment ||
          uri.toFilePath(windows: false).contains(RegExp(r'[\r\n\x00]'))) {
        throw const FormatException('Invalid local path');
      }
      return uri.toString();
    }
    final open = LinuxVideoPlayer.openMedia;
    if (open == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        (source.podcast &&
            (source.headers?.isNotEmpty == true ||
                source.inlineDashManifest != null)) ||
        (source.formatHint != null &&
            source.formatHint != VideoFormat.other &&
            (source.formatHint != VideoFormat.dash ||
                source.inlineDashManifest == null))) {
      throw UnsupportedError('No approved Linux media route');
    }
    final route = await open(
        uri,
        {
          for (final header
              in source.headers?.entries ?? const <MapEntry<String, String?>>[])
            if (header.value != null) header.key: header.value!,
        },
        () => current,
        source.inlineDashManifest,
        source.podcast);
    if (!current) {
      await route.close();
      return null;
    }
    _route = route;
    if (route.uri.scheme != 'http' ||
        route.uri.host != '127.0.0.1' ||
        !route.uri.hasPort ||
        route.uri.userInfo.isNotEmpty) {
      throw const FormatException('Expected a local media route');
    }
    return route.uri.toString();
  }

  Future<void> open(
      kit.Player Function(kit.PlayerConfiguration)? factory) async {
    // libmpv can stop reporting metadata after opening an audio-only response
    // on a video route. Bound preparation even in the absence of an error.
    _opening = Timer(const Duration(seconds: 30), fail);
    final url = await _resolveSource();
    if (!current || url == null) return;
    final dash = source.inlineDashManifest != null;
    final configuration = kit.PlayerConfiguration(
      pitch: true,
      muted: source.videoOnly,
      protocolWhitelist:
          _route == null ? const ['file'] : const ['http', 'tcp'],
    );
    final decoder = player = factory?.call(configuration) ??
        kit.Player(configuration: configuration);
    final platform = decoder.platform;
    if (platform is kit.NativePlayer) {
      final controller = video.VideoController(decoder);
      WidgetsBinding.instance.ensureVisualUpdate();
      await controller.platform.future;
      if (!current) return;
      view.controller.value = controller;
      // Only the app-generated static MPD may address child resources.
      await Future.wait([
        platform.setProperty('ytdl', 'no'),
        platform.setProperty('autoload-files', 'no'),
        platform.setProperty('sub-auto', 'no'),
        platform.setProperty('audio-file-auto', 'no'),
        platform.setProperty('access-references', dash ? 'yes' : 'no'),
        platform.setProperty('cache-on-disk', 'no'),
        platform.setProperty('demuxer', 'lavf'),
        if (dash)
          platform.setProperty('demuxer-lavf-format', 'dash')
        else
          platform.setProperty('demuxer-lavf-o',
              'format_whitelist=[mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,avi,ogg,flac,mp3,aac,wav],protocol_whitelist=[${configuration.protocolWhitelist.join(',')}]'),
        if (source.videoOnly) platform.setProperty('aid', 'no'),
      ]);
      if (!current) return;
    }
    void ready(Object? _) {
      if (!current || _initialized) return;
      final state = decoder.state;
      final duration = source.overriddenDuration ?? state.duration;
      final width = state.width ?? 0;
      final height = state.height ?? 0;
      if ((!source.podcast && (width <= 0 || height <= 0)) ||
          (!source.liveStream && duration <= Duration.zero)) {
        return;
      }
      _opening?.cancel();
      _initialized = true;
      view.events.add(VideoEvent(
        key: source.key,
        eventType: VideoEventType.initialized,
        duration: duration,
        isLiveStream: source.liveStream,
        size: width > 0 && height > 0
            ? Size(width.toDouble(), height.toDouble())
            : null,
        position: state.position,
      ));
    }

    // Disposing this source's Player closes all its streams.
    decoder.stream.width.listen(ready);
    decoder.stream.height.listen(ready);
    decoder.stream.duration.listen(ready);
    decoder.stream.buffering.listen((buffering) {
      if (!current) return;
      view.events.add(VideoEvent(
        key: source.key,
        eventType: buffering
            ? VideoEventType.bufferingStart
            : VideoEventType.bufferingEnd,
      ));
    });
    decoder.stream.buffer.listen((end) {
      if (!current) return;
      view.events.add(VideoEvent(
        key: source.key,
        eventType: VideoEventType.bufferingUpdate,
        buffered: [DurationRange(Duration.zero, end)],
      ));
    });
    decoder.stream.completed.listen((completed) {
      if (!current || !completed) return;
      if (!_initialized || _route?.isRetryableFailure() == true) {
        fail();
        return;
      }
      view.events.add(
          VideoEvent(key: source.key, eventType: VideoEventType.completed));
    });
    decoder.stream.error.listen((_) => fail());
    await Future.wait([
      if (!source.videoOnly && view.volume != 100)
        decoder.setVolume(view.volume),
      if (view.loop != kit.PlaylistMode.none)
        decoder.setPlaylistMode(view.loop),
      if (view.pitch != 1) decoder.setPitch(view.pitch),
    ]);
    if (!current) return;
    final media =
        kit.Media(url, httpHeaders: const {}, start: source.initialPosition);
    if (platform is kit.NativePlayer) {
      // Player.open writes a temporary playlist. Open just this one media
      // resource directly, preserving media_kit's per-item start position.
      platform.current = [media];
      await platform.command(['loadfile', media.uri, 'replace']);
    } else {
      await decoder.open(media, play: false);
    }
  }
}
