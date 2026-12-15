import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:logging/logging.dart';
import 'package:river_player/river_player.dart';

import '../../app/states/app.dart';
import '../../globals.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../main.dart' show isTv;
import '../../network/network_proxy.dart';
import '../../player/states/player.dart';
import '../models/podcast.dart';
import '../services/podcast_progress_store.dart';
import '../services/podcast_url.dart';
import 'podcast_transcript_action.dart';

Future<void> showPodcastVideo(BuildContext context,
    {required PodcastEpisode episode,
    required String profileId,
    String? localPath}) async {
  final app = context.read<AppCubit>();
  final session = app.state;
  final player = context.read<PlayerCubit>();
  bool current() =>
      !app.isClosed &&
      !player.isClosed &&
      db.profileId == profileId &&
      app.state.profileId == session.profileId &&
      app.state.sessionRevision == session.sessionRevision &&
      !app.state.globalLoading &&
      !app.state.sessionRecoveryRequired &&
      !NetworkProxy.instance.isChanging;
  if (!current()) return;
  final android = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  // Only Android implements the native podcast source.
  if (localPath == null && !android) {
    throw UnsupportedError('Publisher video requires Android.');
  }
  final source = localPath != null && !android
      ? BetterPlayerDataSource.file(localPath)
      : BetterPlayerDataSource(
          BetterPlayerDataSourceType.podcast,
          localPath == null
              ? PodcastUrlPolicy.parse(episode.mediaUrl).toString()
              : Uri.file(localPath, windows: false).toString());
  await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => _PodcastVideoPage(
          episode: episode,
          source: source,
          app: app,
          player: player,
          isCurrent: current,
          progress: PodcastProgressStore.forProfile(db, profileId))));
}

class _PodcastVideoPage extends StatefulWidget {
  final PodcastEpisode episode;
  final BetterPlayerDataSource source;
  final PlayerCubit player;
  final AppCubit app;
  final bool Function() isCurrent;
  final PodcastProgressStore progress;

  const _PodcastVideoPage(
      {required this.episode,
      required this.source,
      required this.player,
      required this.app,
      required this.isCurrent,
      required this.progress});

  @override
  State<_PodcastVideoPage> createState() => _PodcastVideoPageState();
}

class _PodcastVideoPageState extends State<_PodcastVideoPage> {
  BetterPlayerController? _controller;
  late final StreamSubscription<AppState> _appChanges;
  bool _retired = false;
  bool _ready = false;
  bool _failed = false;
  bool _waitingForSync = false;
  bool _completed = false;
  final _checkpointClock = Stopwatch()..start();
  Duration? _lastCheckpoint;

  @override
  void initState() {
    super.initState();
    _appChanges = widget.app.stream.listen((_) {
      if (!widget.isCurrent()) _close();
    });
    scheduleMicrotask(() {
      if (mounted && !_retired && widget.isCurrent()) unawaited(_start());
    });
  }

  Future<void> _start() async {
    try {
      await widget.player.prepareForPodcastVideo(_close);
      if (!mounted || _retired || !widget.isCurrent()) return;
      final saved = await widget.progress.read(widget.episode.id);
      if (!mounted || _retired || !widget.isCurrent()) return;
      final useSync = widget.progress.canSync(widget.episode);
      final controller = BetterPlayerController(BetterPlayerConfiguration(
          autoPlay: !useSync,
          fit: BoxFit.contain,
          errorBuilder: (context, _) => _error(context),
          controlsConfiguration: const BetterPlayerControlsConfiguration(
              enableFullscreen: false,
              enablePip: false,
              enableSubtitles: false,
              enableQualities: false,
              enableAudioTracks: false)));
      if (isTv) controller.setControlsAlwaysVisible(true);
      setState(() {
        _controller = controller;
        _waitingForSync = useSync;
      });
      await controller.setupDataSource(widget.source,
          initialPosition: saved?.completed == false ? saved?.position : null);
      if (!mounted || _retired || !widget.isCurrent()) return;
      if (useSync) {
        final duration = controller.videoPlayerController?.value.duration;
        if (duration != null && duration > Duration.zero) {
          final synced = await widget.progress
              .readSynced(widget.episode, duration)
              .catchError((Object _) => null);
          if (!mounted || _retired || !widget.isCurrent()) return;
          if (synced != null) await controller.seekTo(synced.position);
        }
        if (!mounted || _retired || !widget.isCurrent()) return;
      }
      _ready = true;
      if (useSync) {
        setState(() => _waitingForSync = false);
        controller.addEventsListener(_onPlaybackEvent);
        await controller.play();
      }
    } catch (_) {
      if (mounted && !_retired) setState(() => _failed = true);
    }
  }

  void _onPlaybackEvent(BetterPlayerEvent event) {
    switch (event.betterPlayerEventType) {
      case BetterPlayerEventType.finished:
        _completed = true;
        _saveCheckpoint();
      case BetterPlayerEventType.pause:
        _saveCheckpoint();
      case BetterPlayerEventType.seekTo:
        _completed = false;
        _saveCheckpoint();
      case BetterPlayerEventType.progress:
        final now = _checkpointClock.elapsed;
        if (!_completed &&
            (_lastCheckpoint == null ||
                now - _lastCheckpoint! >= const Duration(seconds: 15))) {
          _saveCheckpoint();
        }
      default:
        break;
    }
  }

  void _saveCheckpoint() {
    final value = _controller?.videoPlayerController?.value;
    final duration = value?.duration;
    if (!_ready ||
        value == null ||
        duration == null ||
        !value.initialized ||
        value.hasError) {
      return;
    }
    _lastCheckpoint = _checkpointClock.elapsed;
    final position = value.position;
    final progress = PodcastProgress(
        position: position,
        duration: duration,
        completed:
            _completed || (duration > Duration.zero && position >= duration));
    unawaited(widget.progress
        .save(widget.episode.id, progress, episode: widget.episode)
        .catchError((Object error) => Logger('PodcastVideo').warning(
            'Could not save podcast position (${error.runtimeType}).')));
  }

  void _release() {
    if (_retired) return;
    _retired = true;
    widget.player.releasePodcastVideo(_close);
    _saveCheckpoint();
    _controller?.removeEventsListener(_onPlaybackEvent);
    _controller?.dispose();
  }

  void _close() {
    if (!mounted || _retired) return;
    _release();
    final route = ModalRoute.of(context);
    // A replacement route can claim playback while its navigator is building.
    scheduleMicrotask(() {
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
  }

  @override
  void dispose() {
    unawaited(_appChanges.cancel());
    _release();
    super.dispose();
  }

  Widget _error(BuildContext context) =>
      Center(child: Text(AppLocalizations.of(context)!.podcastPlaybackError));

  @override
  Widget build(BuildContext context) {
    final controller = _waitingForSync ? null : _controller;
    return Scaffold(
        appBar: AppBar(title: Text(widget.episode.title), actions: [
          if (widget.episode.transcripts.isNotEmpty)
            PodcastTranscriptAction(
                episode: widget.episode,
                profileId: widget.app.state.profileId,
                isCurrent: () => !_retired && widget.isCurrent()),
        ]),
        body: SafeArea(
            child: _failed
                ? _error(context)
                : controller == null
                    ? const Center(child: CircularProgressIndicator())
                    : Shortcuts(
                        shortcuts: const {
                            SingleActivator(LogicalKeyboardKey.select):
                                ActivateIntent(),
                          },
                        child: Center(
                            child: BetterPlayer(controller: controller)))));
  }
}
