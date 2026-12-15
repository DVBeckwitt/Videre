import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../globals.dart';
import '../../network/network_proxy.dart';
import '../models/watch_cast_transport.dart';
import '../states/player.dart';
import 'watch_cast_manifest.dart';
import 'watch_cast_sender.dart';
import 'watch_cast_source.dart';

final watchCastSession = WatchCastSession();

class WatchCastSession extends ChangeNotifier implements WatchCastTransport {
  PlayerCubit? _player;
  WatchCastSender? _sender;
  WatchCastRelay? _relay;
  StreamSubscription<PlayerState>? _owner;
  Timer? _poller;
  bool Function()? _sameVideo;
  bool _polling = false;
  bool _starting = false;
  bool _active = false;
  bool _stopping = false;
  bool _playing = false;
  int _generation = 0;
  Duration _position = Duration.zero;

  WatchCastReceiver? receiver;
  WatchCastFailure? failure;

  bool get busy => _starting || _stopping;
  bool get active => _active && isCurrent;
  @override
  bool get isCurrent => _active && (_sameVideo?.call() ?? false);
  @override
  bool get isPlaying => _playing;
  @override
  Duration get position => _position;

  Future<void> start(PlayerCubit player, WatchCastReceiver output) async {
    if (receiver != null || busy) return;
    _starting = true;
    failure = null;
    receiver = output;
    final generation = ++_generation;
    notifyListeners();

    final profile = db.profileId;
    final occurrence = player.playbackOccurrenceRevision;
    final backend = player.backendPlaybackGeneration;
    final state = player.state;
    final video = state.currentlyPlaying;
    final proxyRevision = NetworkProxy.instance.revision;
    bool sameVideo() =>
        !player.isClosed &&
        profile == db.profileId &&
        occurrence == player.playbackOccurrenceRevision &&
        backend == player.backendPlaybackGeneration &&
        !player.state.isClosing &&
        !player.state.isHidden &&
        !player.state.isAudio &&
        player.state.currentlyPlaying?.videoId == video?.videoId &&
        proxyRevision == NetworkProxy.instance.revision;

    _player = player;
    _sameVideo = sameVideo;
    _owner = player.stream.listen(
      (_) {
        if (!sameVideo()) unawaited(stop(returnToPhone: false));
      },
      onDone: () => unawaited(stop(returnToPhone: false)),
    );
    NetworkProxy.instance.addBeforeApply(_releaseForNetworkChange);
    bool current() => generation == _generation && sameVideo();
    WatchCastSender? sender;
    WatchCastRelay? relay;
    try {
      if (video == null || !sameVideo()) {
        throw WatchCastFailure.unsupportedVideo;
      }
      WatchCastSource? progressive;
      try {
        progressive = selectWatchCastSource(video);
      } on WatchCastFailure catch (error) {
        if (error != WatchCastFailure.unsupportedVideo) rethrow;
      }
      final server =
          (video.backendPlayback ?? video.playbackConnection)!.server;
      final adaptive = await buildWatchCastAdaptive(video,
          isCurrent: current,
          loadCaption: (caption) => service.getSharedPlaybackCaptions(
              video.videoId, caption,
              server: server, isCurrent: current));
      if (!current()) return;
      if (adaptive == null && progressive == null) {
        throw WatchCastFailure.unsupportedVideo;
      }
      final attempts = [
        if (adaptive != null) adaptive,
        if (progressive != null) null,
      ];
      for (final manifest in attempts) {
        try {
          final connected = switch (output.kind) {
            WatchCastKind.fcast => await FWatchCastSender.connect(output),
            WatchCastKind.chromecast =>
              await ChromeWatchCastSender.connect(output),
          };
          sender = connected;
          if (!current()) return;
          _sender = connected;
          final opened = await WatchCastRelay.start(
              progressive, connected.localAddress, connected.peerAddress,
              manifest: manifest?.manifest,
              mediaResources: manifest?.resources ?? const {},
              captionResources: manifest?.textResources ?? const {});
          relay = opened;
          if (!current()) return;
          _relay = opened;

          await connected.load(opened.url, manifest?.mime ?? progressive!.mime,
              video.title ?? video.videoId, player.state.position);
          final playback = await _waitForProgress(connected, opened, current);
          if (playback == null || !current()) return;
          final wasPlaying = player.state.isPlaying;
          if (!wasPlaying) await connected.pause();
          if (!current()) return;
          player.pause();
          _position = playback.position;
          _playing = wasPlaying;
          _active = true;
          player.watchCastTransport = this;
          _poller = Timer.periodic(const Duration(milliseconds: 500), (_) {
            unawaited(_poll(generation));
          });
          notifyListeners();
          return;
        } catch (error) {
          if (manifest == null ||
              progressive == null ||
              relay == null ||
              error == WatchCastFailure.unsupportedReceiver) {
            rethrow;
          }
          // A receiver may support progressive loading while rejecting DASH.
          _sender = null;
          _relay = null;
          await _close(sender, relay);
          sender = null;
          relay = null;
          if (!current()) return;
        }
      }
    } catch (error) {
      if (current()) {
        failure =
            error is WatchCastFailure ? error : WatchCastFailure.unavailable;
      }
    } finally {
      if (generation == _generation && !_active) {
        await stop(returnToPhone: false);
      } else if (!current()) {
        await _close(sender, relay);
      }
      _starting = false;
      notifyListeners();
    }
  }

  Future<WatchCastStatus?> _waitForProgress(WatchCastSender sender,
      WatchCastRelay relay, bool Function() current) async {
    Duration? first;
    final deadline = Stopwatch()..start();
    while (current() && deadline.elapsed < const Duration(seconds: 14)) {
      final status = await sender.status();
      if (!current()) return null;
      if (status.phase == WatchCastPhase.lost) {
        throw WatchCastFailure.connectionLost;
      }
      if (relay.hasServedMedia && status.phase == WatchCastPhase.playing) {
        first ??= status.position;
        if (status.position - first >= const Duration(milliseconds: 200)) {
          return status;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (!current()) return null;
    throw WatchCastFailure.noProgress;
  }

  Future<void> _poll(int generation) async {
    final sender = _sender;
    if (_polling || sender == null || !_active) return;
    if (!isCurrent) {
      await stop(returnToPhone: false);
      return;
    }
    _polling = true;
    try {
      final status = await sender.status().timeout(const Duration(seconds: 3));
      if (generation != _generation) return;
      switch (status.phase) {
        case WatchCastPhase.waiting:
          return;
        case WatchCastPhase.lost:
          failure = WatchCastFailure.connectionLost;
          await stop();
        case WatchCastPhase.ended:
          _playing = false;
          await stop();
        case WatchCastPhase.playing:
        case WatchCastPhase.paused:
          _position = status.position;
          _playing = status.phase == WatchCastPhase.playing;
          notifyListeners();
      }
    } catch (_) {
      if (generation == _generation) {
        failure = WatchCastFailure.connectionLost;
        await stop();
      }
    } finally {
      _polling = false;
    }
  }

  void _command(Future<void> Function(WatchCastSender) command) {
    final sender = _sender;
    if (!isCurrent || sender == null) return;
    final generation = _generation;
    unawaited(command(sender)
        .timeout(const Duration(seconds: 4))
        .catchError((Object _) async {
      if (generation != _generation) return;
      failure = WatchCastFailure.connectionLost;
      await stop();
    }));
  }

  @override
  void play() => _command((sender) => sender.play());

  @override
  void pause() => _command((sender) => sender.pause());

  @override
  void seek(Duration value) => _command((sender) => sender.seek(value));

  Future<void> _releaseForNetworkChange() => stop(returnToPhone: false);

  Future<void> stop({bool returnToPhone = true}) async {
    if (receiver == null || _stopping) return;
    _stopping = true;
    _generation++;
    final player = _player;
    final sameVideo = _sameVideo;
    final shouldRestore = _active && returnToPhone;
    final sender = _sender;
    final relay = _relay;
    _active = false;
    _poller?.cancel();
    _poller = null;
    _player = null;
    _sameVideo = null;
    _sender = null;
    _relay = null;
    if (player?.watchCastTransport == this) player!.watchCastTransport = null;
    NetworkProxy.instance.removeBeforeApply(_releaseForNetworkChange);
    await _owner?.cancel();
    _owner = null;
    try {
      if (shouldRestore && sender != null) {
        final latest =
            await sender.status().timeout(const Duration(seconds: 1));
        if (latest.phase == WatchCastPhase.playing ||
            latest.phase == WatchCastPhase.paused) {
          _position = latest.position;
          _playing = latest.phase == WatchCastPhase.playing;
        }
      }
    } catch (_) {
      // Resume from the most recent successfully read status.
    }
    await _close(sender, relay);
    if (shouldRestore && player != null && sameVideo?.call() == true) {
      player.seek(_position);
      if (_playing) player.play();
    }
    receiver = null;
    _stopping = false;
    notifyListeners();
  }

  Future<void> _close(WatchCastSender? sender, WatchCastRelay? relay) async {
    await Future.wait([
      if (sender != null)
        sender.close().timeout(const Duration(seconds: 2)).catchError((_) {}),
      if (relay != null) relay.close().catchError((_) {}),
    ]);
  }
}
