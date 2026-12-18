part of 'player.dart';

typedef _MusicRecordingBackup = ({
  String videoId,
  BackendPlayback primaryRequest,
  Server target,
});

/// Music rows can resolve a route asynchronously before they reach a player
/// entry point. Carry the initiating tap across those awaits, including when
/// an older resolver finishes after a newer row was tapped.
class _MusicTap {
  final PlayerCubit owner;
  final MusicSelectionOccurrence occurrence;
  final Future<void> Function(bool Function() current) play;
  final bool Function()? isCurrent;
  final Object scope;
  final done = Completer<void>();
  final trace = MusicPlaybackTrace();
  final startupBudget = MusicStartupBudget();
  VoidCallback? releaseRecommendation;
  VoidCallback? releaseOpening;
  int? openingGeneration;
  bool committed = false;
  bool presentationDismissed = false;
  final _MusicRecordingBackup? backupAttempt;
  final ({Video video, Server server})? instanceChoice;
  final bool showOpeningPlayer;
  final Route<dynamic>? openingRoute;
  final bool retry;
  _MusicRecordingBackup? offeredBackup;
  RecordingPlaybackFailure? failure;
  Video? refusedInstanceEntry;

  _MusicTap(
      this.owner,
      this.occurrence,
      this.play,
      this.isCurrent,
      this.scope,
      this.backupAttempt,
      this.instanceChoice,
      this.showOpeningPlayer,
      this.openingRoute,
      {required this.retry});

  bool get current =>
      identical(this, owner._musicTap) &&
      owner._playbackSessionScope == scope &&
      (committed || isCurrent?.call() != false);

  void recordFailure(Video? entry, RecordingPlaybackFailure details) {
    failure = details;
    if (details.error case final error?) {
      MusicPlaybackTrace.event(
          details.stage == RecordingFailureStage.metadata
              ? MusicPlaybackStage.metadata
              : MusicPlaybackStage.decoder,
          trace: trace,
          error: details.reason == PlaybackFailureReason.separateMediaHost
              ? details.reason
              : error);
    }
    refusedInstanceEntry = details.offersNadekoInstanceChoice ? entry : null;
  }

  void trackNadekoAttempt(
      Video entry, Server? instance, RecordingFailureStage stage) {
    if (failure?.error != null) return;
    if (!isNadekoPlaybackOrigin(instance) ||
        entry.downloadPlaybackOnly ||
        entry.explicitMusicDownload != null ||
        CachedMusicPlayback.of(entry) != null ||
        isLocalMusicPlaybackId(entry.videoId)) {
      failure = null;
      refusedInstanceEntry = null;
      return;
    }
    recordFailure(
        entry,
        RecordingPlaybackFailure(
            error: null, instance: instance, stage: stage));
  }

  void finish() {
    releaseRecommendation?.call();
    releaseRecommendation = null;
    if (!done.isCompleted) done.complete();
  }
}

extension on PlayerCubit {
  T _withMusicTrace<T>(IdedVideo entry, T Function() load) {
    final enclosing = MusicPlaybackTrace.current;
    if (enclosing != null && !enclosing.closed ||
        MusicPlaybackTrace.role != null &&
            MusicPlaybackTrace.role != MusicRequestRole.selected) {
      return load();
    }
    final id = playbackQueueId(entry);
    final pending = _pendingMusicTrace;
    if (pending != null && pending.occurrence == id && !pending.trace.closed) {
      return pending.trace.run(load);
    }
    pending?.trace.finish(MusicPlaybackOutcome.cancelled);
    final trace = MusicPlaybackTrace();
    _pendingMusicTrace = (occurrence: id, trace: trace);
    return trace.run(load);
  }

  _MusicTap? get _originatingMusicTap {
    final tap = Zone.current[_MusicTap] as _MusicTap?;
    return identical(tap?.owner, this) ? tap : null;
  }

  Future<void> _runMusicTap(_MusicTap tap) async {
    try {
      await MusicStartupPriority.runSelected(
          tap.startupBudget,
          () => tap.trace.run(() => runZoned(() {
                if ((tap.releaseRecommendation != null ||
                        _runtimeAudio?.preparingForDiscovery == true) &&
                    _canInitializeColdMusicDecoder(tap)) {
                  _runtimeAudio?.initializeColdMusicDecoder(tap.trace);
                }
                return tap.play(() => tap.current);
              }, zoneValues: {
                _MusicTap: tap,
                MusicStartupBudget: tap.startupBudget
              })));
    } catch (error) {
      log.fine('Could not open selected song (${error.runtimeType})');
    } finally {
      if (identical(tap, _musicTap)) {
        if (!tap.current) {
          cancelPendingMusicSelection();
        } else if (!tap.committed) {
          _failMusicTap(tap);
        } else if (musicSelectionFeedback.value == null) {
          _retireMusicTap();
        }
      }
      tap.finish();
    }
  }

  void _retireMusicTap() {
    final tap = _musicTap;
    if (tap == null) return;
    tap.releaseOpening?.call();
    if (!tap.committed) _releaseMusicStartupPriority(tap.startupBudget);
    if (!tap.committed || !identical(_decoderMusicTrace?.trace, tap.trace)) {
      _runtimeAudio?.cancelColdMusicDecoder(tap.trace);
      tap.trace.finish(MusicPlaybackOutcome.cancelled);
    }
    _musicTap = null;
    _stopObservingMusicSelectionSession();
    musicSelectionFeedback.value = null;
    tap.finish();
  }

  void _failMusicTap(_MusicTap tap) {
    if (!identical(tap, _musicTap) ||
        musicSelectionFeedback.value?.failed == true) {
      return;
    }
    tap.openingGeneration = null;
    tap.releaseOpening?.call();
    tap.releaseOpening = null;
    _releaseMusicStartupPriority(tap.startupBudget);
    _runtimeAudio?.cancelColdMusicDecoder(tap.trace);
    if (_preparingSelectedSong) _abandonMusicSelection();
    tap.trace.finish(MusicPlaybackOutcome.failed, error: tap.failure?.error);
    if (tap.presentationDismissed) {
      _retireMusicTap();
      return;
    }
    musicSelectionFeedback.value = MusicSelectionStatus(tap.occurrence,
        failed: true,
        showOpeningPlayer: tap.showOpeningPlayer,
        openingRoute: tap.openingRoute,
        failure: tap.failure,
        backup: tap.offeredBackup?.target);
  }

  void _completeMusicTap(_MusicTap tap) {
    if (!identical(tap, _musicTap)) return;
    tap.openingGeneration = null;
    musicSelectionFeedback.value = null;
    if (tap.done.isCompleted) _retireMusicTap();
  }
}
