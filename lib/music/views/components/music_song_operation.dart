import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_song_radio.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/audio_playback_sources.dart';
import 'package:clipious/player/models/music_playback_trace.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/player_modal_back_handler.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/service.dart' show VideoLoadObserver;
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart' as audio;

typedef MusicPreviewSelection = ({
  Video song,
  Future<void> released,
  bool Function() isCurrent,
  bool Function() dismissed,
});

class MusicSongOperation extends StatefulWidget {
  final Video song;
  final PlayerCubit player;
  final bool Function() isSessionCurrent;
  final Stream<Object?> sessionChanges;
  final Widget Function(Video song, bool Function() isCurrent)?
      previewSaveAction;
  final ValueChanged<MusicPreviewSelection>? onPlayFullSong;

  const MusicSongOperation({
    super.key,
    required this.song,
    required this.player,
    required this.isSessionCurrent,
    required this.sessionChanges,
    this.previewSaveAction,
    this.onPlayFullSong,
  });

  @override
  State<MusicSongOperation> createState() => _MusicSongOperationState();
}

class _PreviewSample {
  final retired = Completer<void>();
  audio.AudioPlayer? decoder;
}

enum _PreviewState { loading, playing, ended, failed }

class _MusicSongOperationState extends State<MusicSongOperation>
    with WidgetsBindingObserver {
  static const _previewLimit = Duration(seconds: 15);
  // A dismissed dialog may still be releasing native audio. The next preview
  // on this player waits for that release before opening its own decoder.
  static final _fullSongRelease = Expando<Future<void>>();
  final _proxy = NetworkProxy.instance;
  final _subscriptions = <StreamSubscription<Object?>>[];
  late final int _proxyRevision;
  late final PlayerCubit _player;
  late final bool Function() _sessionCurrent;
  late final int _occurrence;
  late final int _selection;
  late final int _positionGeneration;
  late int _transport;
  late List<Video> _songs = [widget.song];
  int _songIndex = 0;
  int _previewSelectionRevision = 0;
  double _dragDistance = 0;
  ModalRoute<dynamic>? _route;
  _PreviewSample? _sample;
  _PreviewState _previewState = _PreviewState.loading;
  Future<void> _audioIdle = Future<void>.value();
  Future<void>? _release;
  AudioSession? _audioSession;
  Future<bool>? _focusActivation;
  bool _resumeMusic = false;
  bool _sessionInvalidated = false;
  bool _dismissRequested = false;
  bool _accepted = false;
  bool _finished = false;
  bool _cancelled = false;
  bool _started = false;

  Video get _currentSong => _songs[_songIndex];

  bool get _sameOccurrence =>
      !_player.isClosed &&
      _player.playbackOccurrenceRevision == _occurrence &&
      _player.musicSelectionRequestRevision == _selection;

  bool get _sameTransport =>
      _sameOccurrence &&
      _player.playbackPositionGeneration == _positionGeneration &&
      _player.transportIntentRevision == _transport;

  bool get _playbackContextCurrent =>
      !_sessionInvalidated &&
      !_proxy.isChanging &&
      _proxy.revision == _proxyRevision &&
      _sessionCurrent() &&
      _sameTransport;

  bool get _presentationCurrent =>
      mounted && !_dismissRequested && _route?.isCurrent == true;

  bool get _current =>
      _presentationCurrent && !_cancelled && _playbackContextCurrent;

  @override
  void initState() {
    super.initState();
    _player = widget.player;
    _sessionCurrent = widget.isSessionCurrent;
    _audioIdle = _fullSongRelease[_player] ?? _audioIdle;
    _proxyRevision = _proxy.revision;
    _occurrence = widget.player.playbackOccurrenceRevision;
    _selection = widget.player.musicSelectionRequestRevision;
    _positionGeneration = widget.player.playbackPositionGeneration;
    _transport = widget.player.transportIntentRevision;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    if (_started) {
      if (_route?.isCurrent != true && !_dismissRequested) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _route?.isCurrent != true) unawaited(_close());
        });
      }
      return;
    }
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    _proxy.addBeforeApply(_invalidate);
    widget.player.addBeforeProfileSwitch(_invalidate);
    _subscriptions.addAll([
      widget.sessionChanges.listen(_checkCurrent),
      widget.player.stream.listen(_checkCurrent),
    ]);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_run());
    });
  }

  void _checkCurrent(Object? _) {
    if (mounted && !_dismissRequested && !_playbackContextCurrent) {
      unawaited(_close());
    }
  }

  void _finish() {
    if (_finished) return;
    _finished = true;
    final route = _route;
    if (route?.isCurrent == true) {
      route!.navigator!.pop();
    } else if (route?.isActive == true) {
      route!.navigator!.removeRoute(route);
    }
  }

  Future<void> _close({bool restore = true}) async {
    if (_finished) return;
    _dismissRequested = true;
    if (_accepted && mounted) _finish();
    await _stop(restore: restore);
    if (mounted) _finish();
  }

  Future<void> _playFullSong() async {
    final onPlay = widget.onPlayFullSong;
    if (onPlay == null || !_current) return;
    final song = _currentSong;
    late final Future<void> release;
    setState(() {
      _accepted = true;
      release = _stop(restore: false);
      _fullSongRelease[_player] = release;
    });
    // Transfer the explicit selection before waiting for native disposal.
    // The owner can complete it after the dialog and its row are both gone.
    onPlay((
      song: song,
      released: release,
      isCurrent: () =>
          identical(_fullSongRelease[_player], release) &&
          _playbackContextCurrent,
      dismissed: () => _dismissRequested,
    ));
    await release;
    if (mounted) _finish();
  }

  Future<void> _invalidate() {
    _sessionInvalidated = true;
    return _close(restore: false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) unawaited(_invalidate());
  }

  Future<void> _stop({bool restore = true}) {
    _cancelled = true;
    if (!restore) _resumeMusic = false;
    if (_release case final release?) return release;
    _retirePreview();
    return _release = _audioIdle = _audioIdle.then((_) => _releaseAudio());
  }

  void _retirePreview() {
    final sample = _sample;
    _sample = null;
    if (sample == null) return;
    sample.retired.complete();
    _retireDecoder(sample);
  }

  void _retireDecoder(_PreviewSample sample) {
    final decoder = sample.decoder;
    sample.decoder = null;
    if (decoder == null) return;
    // Begin teardown immediately even if the next song's lookup is still pending.
    _audioIdle = Future.wait([_audioIdle, _disposeDecoder(decoder)]);
  }

  Future<void> _disposeDecoder(audio.AudioPlayer decoder) async {
    try {
      await decoder.dispose();
    } catch (_) {
      // A detached decoder cannot continue preview playback.
    }
  }

  Future<void> _releaseAudio() async {
    final activation = _focusActivation;
    _focusActivation = null;
    try {
      final ownsFocus = await activation?.onError((_, __) => false) ?? false;
      final resume = _resumeMusic;
      _resumeMusic = false;
      if (resume && _playbackContextCurrent && _player.canPreviewMusic) {
        _player.play();
        _transport = _player.transportIntentRevision;
      } else if (ownsFocus && _sameTransport && _sessionCurrent()) {
        await _audioSession?.setActive(false);
      }
    } catch (_) {
      // Audio focus can disappear while the app or output is being detached.
    }
  }

  Future<void> _run() async {
    if (!_continueOperation()) return;
    if (!widget.player.canPreviewMusic) {
      setState(() => _previewState = _PreviewState.failed);
      return;
    }
    _startSample();
    try {
      final recommendations =
          RecommendationService.forProfile(db, db.profileId);
      final songs = await loadMusicSongRadio(widget.song,
          isCurrent: () => _current,
          eligible: recommendations.eligibleMusic,
          onPartialResults: (additions) {
            if (_continueOperation()) {
              setState(() => _songs = [..._songs, ...additions]);
            }
          });
      if (!_continueOperation()) return;
      final available = songs.isEmpty ? [widget.song] : songs;
      final selected =
          available.indexWhere((song) => song.videoId == _currentSong.videoId);
      if (selected < 0) {
        await _close();
        return;
      }
      setState(() {
        _songs = available;
        _songIndex = selected;
      });
    } catch (_) {
      _continueOperation(); // A related lookup is optional for previewing.
    }
  }

  bool _continueOperation() {
    if (_current) return true;
    // An opening row can become stale without an AppCubit or PlayerCubit event.
    if (mounted && !_cancelled) unawaited(_close());
    return false;
  }

  void _movePreview(int offset) {
    final next = _songIndex + offset;
    if (!_continueOperation() || next < 0 || next >= _songs.length) return;
    _retirePreview();
    setState(() {
      _songIndex = next;
      _previewSelectionRevision++;
      _previewState = _PreviewState.loading;
    });
    _startSample();
  }

  void _startSample() {
    final sample = _sample = _PreviewSample();
    unawaited(MusicPlaybackTrace.withRole(
        MusicRequestRole.preview, () => _playPreview(sample, _currentSong)));
  }

  bool _sampleIsCurrent(_PreviewSample sample) =>
      identical(_sample, sample) && _current;

  void _settleSample(_PreviewSample sample, _PreviewState state) {
    if (!identical(_sample, sample) || !_continueOperation()) return;
    _retirePreview();
    setState(() => _previewState = state);
    _audioIdle = _audioIdle.then((_) async {
      if (_sample == null) await _releaseAudio();
    });
  }

  Future<void> _playPreview(_PreviewSample sample, Video song) async {
    bool current() => _sampleIsCurrent(sample);
    bool stillSelected() => identical(_sample, sample) && _continueOperation();

    Video? detail;
    try {
      final track = await musicCatalogService.getSongForPlayback(song,
          loadObserver: VideoLoadObserver(isCurrent: current, onRetry: () {}));
      if (!stillSelected()) return;
      final resolved = track.playbackVideo?.preservingMusicMetadataFrom(song);
      detail = resolved;
      if (resolved == null ||
          resolved.videoId != song.videoId ||
          !canUseOnlineMusicSong(resolved)) {
        throw StateError('Preview unavailable');
      }
      final plan = await resolveAudioPlaybackSources(
          video: resolved,
          offlineVideo: null,
          sessionId: 'music-preview:${identityHashCode(sample)}',
          isCurrent: current,
          skipDownload: true);
      await _audioIdle;
      if (!stillSelected()) return;
      final route = plan?.playbackRoute;
      if (plan == null ||
          route == null ||
          !audioPlaybackRouteIsCurrent(route)) {
        throw StateError('Preview source unavailable');
      }
      final length = resolved.lengthSeconds ?? 0;
      final end = length > 0 && length < _previewLimit.inSeconds
          ? Duration(seconds: length)
          : _previewLimit;
      // Keep the existing music playing until the first format is ready.
      // A later renderer failure can resume the same preview on a new format.
      final opening = Stopwatch()..start();
      bool admitted() {
        if (!stillSelected()) return false;
        if (!audioPlaybackRouteIsCurrent(route) ||
            !widget.player.canPreviewMusic) {
          throw StateError('Preview source changed');
        }
        return true;
      }

      var position = Duration.zero;
      for (final source in plan.sources.whereType<audio.UriAudioSource>()) {
        if (!admitted()) return;
        final remaining = const Duration(seconds: 15) - opening.elapsed;
        if (remaining <= Duration.zero) break;
        final decoder = sample.decoder = audio.AudioPlayer(
            handleInterruptions: false,
            handleAudioSessionActivation: false,
            useProxyForRequestHeaders: kIsWeb ||
                (defaultTargetPlatform != TargetPlatform.android &&
                    defaultTargetPlatform != TargetPlatform.linux));
        final outcome = Completer<Object?>();
        void finish(Object? result) {
          if (!outcome.isCompleted) outcome.complete(result);
        }

        final errors = decoder.errorStream.listen(finish);
        final events = decoder.playbackEventStream.listen((event) {
          // Android reports the native position just before a renderer error.
          // A fallback for a partly played clip continues at that offset.
          if (event.updatePosition > position) position = event.updatePosition;
          if (event.processingState == audio.ProcessingState.completed) {
            finish(null);
          }
        });
        try {
          await decoder
              .setAudioSource(
                  audio.ClippingAudioSource(
                      child: source, start: Duration.zero, end: end),
                  initialPosition: position)
              .timeout(remaining);
          if (!admitted()) return;
          if (!outcome.isCompleted) {
            await _activatePreview(decoder, admitted);
            if (!admitted()) return;
          }
          if (!outcome.isCompleted) {
            setState(() => _previewState = _PreviewState.playing);
            // play() may stay pending for the clip, or complete ahead of a
            // native failure. Its return alone does not end this sample.
            unawaited(
                decoder.play().catchError((Object error) => finish(error)));
          }
          final failure = await Future.any<Object?>([
            outcome.future,
            sample.retired.future.then<Object?>((_) => null)
          ]);
          if (!stillSelected()) return;
          if (failure != null) throw failure;
          _settleSample(sample, _PreviewState.ended);
          return;
        } on audio.PlayerException catch (error) {
          if (!stillSelected()) return;
          service.discardPreparedMusic(resolved);
          MusicPlaybackTrace.event(MusicPlaybackStage.decoder, error: error);
          if (error.hasInstanceCooldown ||
              error.retryAfter != null ||
              error.backendRetryable ||
              error.nadekoMediaRefused ||
              !(error.renditionUnplayable ||
                  error.uploadUnavailable ||
                  error.mediaOriginBlocked)) {
            rethrow;
          }
          if (position >= end) {
            _settleSample(sample, _PreviewState.ended);
            return;
          }
          setState(() => _previewState = _PreviewState.loading);
        } finally {
          await errors.cancel();
          await events.cancel();
        }
        if (!admitted()) return;
        _retireDecoder(sample);
        await _audioIdle;
      }
      throw StateError('Preview source unavailable');
    } catch (_) {
      if (detail != null) service.discardPreparedMusic(detail);
      _settleSample(sample, _PreviewState.failed);
    }
  }

  Future<void> _activatePreview(
      audio.AudioPlayer decoder, bool Function() admitted) async {
    final session = _audioSession ?? await AudioSession.instance;
    if (!admitted()) return;
    if (_audioSession == null) {
      _audioSession = session;
      _subscriptions.addAll([
        session.interruptionEventStream.listen((event) {
          if (event.begin) unawaited(_invalidate());
        }),
        session.becomingNoisyEventStream
            .listen((_) => unawaited(_invalidate())),
      ]);
    }
    final player = widget.player;
    if (player.state.isPlaying && player.requestedPlaying) {
      _resumeMusic = true;
      player.pause();
      _transport = player.transportIntentRevision;
    }
    if (player.state.isPlaying) {
      await player.stream
          .timeout(const Duration(seconds: 2))
          .firstWhere((state) => !state.isPlaying || !_current);
    }
    if (!admitted()) return;
    await decoder.setVolume(player.state.muted ? 0 : 1);
    if (!admitted()) return;
    final ownsFocus = await (_focusActivation ??= session.setActive(true));
    if (!admitted()) return;
    if (!ownsFocus) throw StateError('Preview audio focus denied');
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _proxy.removeBeforeApply(_invalidate);
    widget.player.removeBeforeProfileSwitch(_invalidate);
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_stop());
    super.dispose();
  }

  Widget _previewContent(BuildContext context, AppLocalizations locals) {
    final song = _currentSong.musicMetadata!;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onHorizontalDragStart: (_) => _dragDistance = 0,
      onHorizontalDragUpdate: (event) => _dragDistance += event.primaryDelta!,
      onHorizontalDragEnd: (event) {
        if (_dragDistance.abs() < 36) return;
        _movePreview((_dragDistance > 0) == rtl ? 1 : -1);
      },
      child: Semantics(
        liveRegion: true,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(song.title),
          if (song.artist.isNotEmpty) Text(song.artist),
          const SizedBox(height: 12),
          switch (_previewState) {
            _PreviewState.loading => CircularProgressIndicator(
                semanticsLabel: locals.musicPreviewSong),
            _PreviewState.playing => Text(locals.musicPreviewPlaying),
            _PreviewState.ended => Text(locals.musicPreviewEnded),
            _PreviewState.failed => Text(locals.musicPreviewUnavailable),
          },
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final material = MaterialLocalizations.of(context);
    final song = _currentSong;
    final selection = _previewSelectionRevision;
    final saveAction = widget.previewSaveAction;
    return PlayerModalBackHandler(
      priority: 5,
      onBack: () => unawaited(_close()),
      child: PopScope<void>(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) {
            unawaited(_stop());
          } else {
            unawaited(_close());
          }
        },
        child: AlertDialog(
          title: Text(locals.musicPreviewSong),
          content: _previewContent(context, locals),
          actions: [
            if (_songs.length > 1) ...[
              IconButton(
                tooltip: locals.musicPreviewPrevious,
                onPressed: _songIndex > 0 ? () => _movePreview(-1) : null,
                icon: const BackButtonIcon(),
              ),
              IconButton(
                tooltip: locals.musicPreviewNext,
                onPressed: _songIndex < _songs.length - 1
                    ? () => _movePreview(1)
                    : null,
                icon: Icon(
                  Directionality.of(context) == TextDirection.ltr
                      ? Icons.arrow_forward
                      : Icons.arrow_back,
                ),
              ),
            ],
            if (saveAction != null)
              saveAction(
                  song,
                  () =>
                      _current &&
                      _previewSelectionRevision == selection &&
                      identical(_currentSong, song)),
            if (widget.onPlayFullSong != null)
              TextButton(
                onPressed: _cancelled ? null : _playFullSong,
                child: Text(locals.musicPlayFullSong),
              ),
            TextButton(
              autofocus: true,
              onPressed: () => unawaited(_close()),
              child: Text(_previewState != _PreviewState.loading
                  ? material.closeButtonLabel
                  : material.cancelButtonLabel),
            ),
          ],
        ),
      ),
    );
  }
}
