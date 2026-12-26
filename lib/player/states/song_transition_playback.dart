part of 'audio_player.dart';

typedef _CrossfadeTarget = ({
  String occurrence,
  String recording,
  String? file
});

_CrossfadeTarget _crossfadeTarget(IdedVideo entry) => (
      occurrence: playbackQueueId(entry),
      recording: entry is Video ? musicTimelineId(entry) : entry.videoId,
      file: explicitAudioDownloadFingerprint(entry) ??
          (entry is DownloadedVideo ? entry.storageUri : null),
    );

/// Applies gains only to the current Music decoder and its admitted successor.
/// The primary decoder owns the queue, media session and genuine EOF event.
class _SongTransitionPlayback {
  _SongTransitionPlayback(this.owner);

  static const _sampleInterval = Duration(milliseconds: 120);
  static const _sampleLimit = Duration(milliseconds: 350);

  final AudioPlayerCubit owner;
  _ManualSongCrossfade? manualFade;
  int? _tapRevision;
  Expando<AudioSource> _readyAtTap = Expando();
  _StandbyAudio? incoming;
  Timer? _timer;
  String? _afterEof;
  bool _started = false;
  Object? _request;
  bool _intro = false;
  bool _ducked = false;
  bool muted = false;
  bool primaryIsMusic = false;
  double _primaryGain = 1;
  double _secondaryGain = 0;
  double? _overlapSpanMs;
  ({
    int sourceRevision,
    _CrossfadeTarget target,
    Future<Duration> position
  })? _interruptedOverlap;
  final _progressClock = Stopwatch();
  bool _samplingProgress = false;
  Duration? _lastSampleRequest;
  NativePlaybackProgress? _incomingProgress;
  Duration? _incomingAdvancedAt;
  Future<Duration>? _positionBeforeMute;

  bool get _checkNativeProgress =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  bool _canContinueOverlap(_StandbyAudio slot) =>
      _overlapSpanMs != null &&
      owner.player.admitsMusicStandby(slot.entry) &&
      owner._wantsToPlay &&
      owner.player.shouldStartPlayback &&
      slot.decoder.playing &&
      slot.decoder.processingState == ProcessingState.ready &&
      (!_checkNativeProgress || _incomingAdvancedAt != null);

  bool get _hasRecentIncomingProgress {
    final advancedAt = _incomingAdvancedAt;
    return advancedAt != null &&
        _progressClock.elapsed - advancedAt < _sampleLimit;
  }

  double get startVolume => _volumeAt(
      manualFade?.promoted == true ? manualFade!.incomingGain : _primaryGain,
      music: primaryIsMusic);
  SongTransitionMode get _mode => owner.settings.state.songTransitionMode;

  double _volumeAt(double gain, {required bool music}) => muted
      ? 0
      : gain *
          owner.player.sleepTimerGain.value *
          (music ? owner.settings.state.musicPlaybackVolume : 1);

  void _gain(AudioPlayer? decoder, double factor, {bool music = true}) {
    if (decoder == null) return;
    final volume = _volumeAt(factor, music: music);
    if (decoder.volume == volume ||
        (volume != 0 &&
            factor != 1 &&
            (decoder.volume - volume).abs() < 0.001)) {
      return;
    }
    final slot = incoming;
    if (volume == 0 &&
        slot != null &&
        identical(decoder, slot.decoder) &&
        _secondaryGain > 0) {
      // The decoder can keep advancing silently until a later interruption.
      _positionBeforeMute = _audiblePosition(slot);
    }
    unawaited(decoder.setVolume(volume).catchError((Object _) {
      // A closed decoder can no longer contribute to the mix.
    }));
  }

  void applyStartVolume() {
    if (manualFade case final fade?) {
      _applyManualGain(fade, 1);
    } else {
      _gain(owner.audioPlayer, _primaryGain, music: primaryIsMusic);
    }
  }

  void refreshVolume() {
    if (manualFade case final fade?) {
      _applyManualGain(fade, _ducked ? .5 : 1);
      return;
    }
    final duckGain = _ducked ? .5 : 1.0;
    _gain(owner.audioPlayer, _primaryGain * duckGain, music: primaryIsMusic);
    _gain(incoming?.decoder, _secondaryGain * duckGain);
  }

  void refreshSleepVolume() => refreshVolume();

  void setMuted(bool value) {
    muted = value;
    refreshVolume();
  }

  void _watch() {
    _timer ??=
        Timer.periodic(const Duration(milliseconds: 40), (_) => update());
  }

  void _unwatch() {
    _timer?.cancel();
    _timer = null;
  }

  void _pauseStandby(_StandbyAudio slot, {required bool keepPosition}) {
    final prepared = slot.ready;
    final decoder = slot.decoder;
    slot.holdsAudiblePosition = keepPosition;
    _gain(decoder, 0);
    final paused = decoder.pause();
    slot.ready = () async {
      try {
        await paused;
        final source = await prepared;
        if (!keepPosition &&
            source != null &&
            (identical(owner._standbys[playbackQueueId(slot.entry)], slot) ||
                identical(owner._promoted, slot)) &&
            decoder.position != Duration.zero) {
          await decoder.seek(Duration.zero);
        }
        return source;
      } catch (_) {
        return null;
      }
    }();
  }

  void stop({bool release = false, bool keepPosition = false}) {
    final slot = incoming;
    while (manualFade != null) {
      _endManual(manualFade!);
    }
    final started = _started;
    final changedPrimary = _primaryGain != 1;
    incoming = null;
    _request = null;
    _afterEof = null;
    _started = false;
    _intro = false;
    _overlapSpanMs = null;
    _progressClock
      ..stop()
      ..reset();
    _samplingProgress = false;
    _lastSampleRequest = null;
    _incomingProgress = null;
    _incomingAdvancedAt = null;
    _positionBeforeMute = null;
    _primaryGain = 1;
    _secondaryGain = 0;
    _unwatch();
    if (slot != null && started) {
      if (release) {
        _gain(slot.decoder, 0);
        unawaited(slot.decoder.pause().catchError((Object _) {}));
      } else {
        _pauseStandby(slot, keepPosition: keepPosition);
      }
    }
    if (changedPrimary) applyStartVolume();
  }

  void interruption(AudioInterruptionEvent event) {
    _ducked = event.type == AudioInterruptionType.duck && event.begin;
    if (event.begin) {
      final slot =
          incoming ?? owner._standbys[_interruptedOverlap?.target.occurrence];
      final retire = slot != null &&
          (_started || slot.holdsAudiblePosition) &&
          event.type != AudioInterruptionType.duck;
      _fallBackToHandoff(incoming,
          release: retire,
          keepPausedDecoder: event.type == AudioInterruptionType.duck);
      // just_audio can remember a system pause and auto-resume on focus gain.
      // An incoming preview must never resume apart from the selected song.
      if (retire &&
          identical(owner._standbys[playbackQueueId(slot.entry)], slot)) {
        owner._retire(slot.decoder.dispose());
        owner._stage(slot.entry);
      }
    }
    if (!event.begin && event.type == AudioInterruptionType.duck) {
      final decoder = owner.audioPlayer;
      // just_audio changes its volume on the same event. Restore our gain
      // after all listeners have handled the focus gain.
      scheduleMicrotask(() {
        if (!owner.isClosed &&
            owner._ownsParentPlayback &&
            !_ducked &&
            identical(decoder, owner.audioPlayer)) {
          applyStartVolume();
        }
      });
    } else if (!event.begin && muted) {
      applyStartVolume();
    }
  }

  void suspend({bool interrupted = false, bool keepPausedDecoder = false}) {
    if (manualFade case final fade?) {
      if (interrupted) _endManual(fade);
      return;
    }
    final slot = incoming;
    if (slot != null && interrupted) {
      _fallBackToHandoff(slot, keepPausedDecoder: keepPausedDecoder);
    } else if (slot != null || _primaryGain != 1 || _intro) {
      stop();
    }
  }

  void primarySourceReloaded(int previousRevision) {
    final interrupted = _interruptedOverlap;
    if (interrupted == null || interrupted.sourceRevision != previousRevision) {
      return;
    }
    // The primary reopens the same recording on the same queue occurrence.
    // Native source revisions still invalidate samples, but the successor
    // must remember the audio that was heard before this reload.
    _interruptedOverlap = (
      sourceRevision: owner._sourceLoadRevision,
      target: interrupted.target,
      position: interrupted.position,
    );
  }

  void _fallBackToHandoff(_StandbyAudio? slot,
      {bool release = false, bool keepPausedDecoder = false}) {
    var keepPosition = false;
    if (slot != null && _secondaryGain > 0) {
      // The standby may be rewound, replaced on focus loss or evicted before
      // EOF. Remember what was heard independently of that decoder.
      _interruptedOverlap = (
        sourceRevision: owner._sourceLoadRevision,
        target: _crossfadeTarget(slot.entry),
        position: slot.decoder.volume > 0
            ? _audiblePosition(slot)
            : _positionBeforeMute ?? Future.value(Duration.zero),
      );
      // Pausing an admitted decoder retains the samples queued at its output.
      // Seeking to its logical playhead would flush and replay those samples.
      keepPosition = keepPausedDecoder &&
          !release &&
          slot.decoder.volume > 0 &&
          slot.decoder.processingState == ProcessingState.ready &&
          slot.decoder.playbackEvent.errorCode == null;
    }
    stop(release: release, keepPosition: keepPosition);
  }

  Future<Duration> _audiblePosition(_StandbyAudio slot) async {
    final previous = _incomingProgress;
    if (!_checkNativeProgress) return slot.decoder.position;
    if (previous == null) return Duration.zero;
    final latest = await _readProgress(slot);
    if (latest == null || !_followsProgress(latest, previous)) {
      return previous.position;
    }
    return latest.position;
  }

  bool _followsProgress(
          NativePlaybackProgress sample, NativePlaybackProgress previous) =>
      sample.sourceRevision == previous.sourceRevision &&
      sample.sampledAtMillis >= previous.sampledAtMillis &&
      sample.position >= previous.position &&
      !sample.seekPending &&
      !sample.hasError;

  void seek() {
    _interruptedOverlap = null;
    stop();
  }

  Future<({bool continuing, Duration? resumeAt})> switchTo(
      IdedVideo entry, _StandbyAudio? standby) async {
    final id = playbackQueueId(entry);
    final automatic = owner.player.isAutomaticMusicHandoffTo(id);
    final mode = automatic
        ? owner.player.musicTransitionModeTo(entry)
        : SongTransitionMode.seamless;
    final continuing = mode == SongTransitionMode.crossfade &&
        _afterEof == id &&
        identical(standby, incoming) &&
        standby != null &&
        _canContinueOverlap(standby);
    // A delayed Dart timer may miss progress while Android keeps playing.
    // Confirm the same native load before promoting it across a blind interval.
    final lastSample =
        continuing && _checkNativeProgress && !_hasRecentIncomingProgress
            ? _incomingProgress
            : null;
    if (continuing) {
      incoming = null;
      _started = false;
    }
    if (automatic && incoming != null) {
      // Fresh admission can select another source for the same recording.
      _fallBackToHandoff(incoming,
          keepPausedDecoder: identical(standby, incoming));
    } else {
      stop();
    }
    final interrupted = _interruptedOverlap;
    _interruptedOverlap = null;
    _intro = mode == SongTransitionMode.fade;
    _primaryGain = _intro ? 0 : 1;
    if (lastSample != null) {
      final resumeAt = await _resumeAfterStalledHandoff(standby!, lastSample);
      if (resumeAt != null) return (continuing: false, resumeAt: resumeAt);
    }
    final resumeAt = automatic &&
            interrupted != null &&
            interrupted.sourceRevision == owner._sourceLoadRevision &&
            interrupted.target == _crossfadeTarget(entry)
        ? await interrupted.position
        : null;
    return (continuing: continuing, resumeAt: resumeAt);
  }

  void completed() {
    if (manualFade case final fade?) {
      if (!fade.promoted) return;
      _endManual(fade);
    }
    final target = owner.player.automaticMusicSuccessor;
    final slot = incoming;
    if (slot != null &&
        _secondaryGain > 0 &&
        _canContinueOverlap(slot) &&
        target != null &&
        playbackQueueId(slot.entry) == playbackQueueId(target) &&
        owner.player.musicTransitionModeTo(target) ==
            SongTransitionMode.crossfade) {
      _afterEof = playbackQueueId(target);
      _primaryGain = 0;
      _secondaryGain = 1;
      _gain(slot.decoder, 1);
      _watch();
    } else {
      _fallBackToHandoff(slot);
    }
  }

  void update({Duration? position}) {
    if (manualFade case final fade?) {
      _updateManual(fade);
      return;
    }
    final mode = _mode;
    if (mode != SongTransitionMode.crossfade && incoming != null) {
      // A preference change ends the overlap. The automatic successor still
      // starts from the audio that already played.
      _fallBackToHandoff(incoming, keepPausedDecoder: true);
    }
    final end = _afterEof;
    if (end != null) {
      final slot = incoming;
      if (slot == null ||
          !_canContinueOverlap(slot) ||
          !owner.player.isAutomaticMusicHandoffTo(end) ||
          owner.player.musicTransitionModeTo(slot.entry) !=
              SongTransitionMode.crossfade ||
          owner.player.playbackInterrupted) {
        _fallBackToHandoff(slot);
      } else {
        _sampleIncomingIfDue(slot);
      }
      return;
    }
    if (mode != SongTransitionMode.fade &&
        mode != SongTransitionMode.crossfade) {
      suspend();
      return;
    }
    final decoder = owner.audioPlayer;
    // just_audio's position and player-state streams dispatch independently.
    // A final position tick can already see native EOF before its state
    // notification. Let completed() decide the audible successor exactly once.
    if (_overlapSpanMs != null &&
        owner._ownsParentPlayback &&
        owner._sourceAdmitted &&
        owner._loadingGeneration == null &&
        decoder?.processingState == ProcessingState.completed) {
      return;
    }
    if (decoder == null ||
        owner._silenceSkippingOrUpdating ||
        !owner._sourceAdmitted ||
        !owner._ownsParentPlayback ||
        owner._loadingGeneration != null ||
        owner._abRepeat.isActive ||
        !owner._wantsToPlay ||
        _ducked ||
        owner._focusInterrupted ||
        !owner.player.shouldStartPlayback ||
        !decoder.playing ||
        decoder.processingState != ProcessingState.ready) {
      suspend(
          interrupted: decoder != null &&
              (!decoder.playing ||
                  decoder.processingState == ProcessingState.buffering));
      return;
    }
    final duration = decoder.duration ?? owner.state.audioLength;
    if (duration <= Duration.zero) {
      suspend();
      return;
    }
    final at = position ?? decoder.position;
    final speed = decoder.speed;
    final requestedMs = owner.settings.state.songTransitionSeconds * 1000.0;
    final span =
        (duration.inMilliseconds / (2 * speed)).clamp(1.0, requestedMs);
    final remainingMs = (duration - at).inMilliseconds / speed;
    if (_intro &&
        mode == SongTransitionMode.fade &&
        at.inMilliseconds / speed < span) {
      _primaryGain = (at.inMilliseconds / speed / span).clamp(0.0, 1.0);
      applyStartVolume();
      _watch();
      return;
    }
    _intro = false;
    if (remainingMs > span) {
      // A timing change can move the primary outside the overlap without a
      // seek. Keep the successor's audible position for its eventual handoff.
      suspend(interrupted: true, keepPausedDecoder: true);
      return;
    }
    final target = owner.player.automaticMusicSuccessor;
    if (target == null ||
        owner.player.musicTransitionModeTo(target) ==
            SongTransitionMode.seamless) {
      // A temporarily blocked handoff can enable the same successor again.
      suspend(interrupted: true, keepPausedDecoder: true);
      return;
    }
    if (mode == SongTransitionMode.fade) {
      _primaryGain = (remainingMs / span).clamp(0.0, 1.0);
      applyStartVolume();
      _watch();
      return;
    }
    final successorId = playbackQueueId(target);
    final interrupted = _interruptedOverlap;
    if (interrupted != null &&
        interrupted.sourceRevision == owner._sourceLoadRevision &&
        interrupted.target == _crossfadeTarget(target)) {
      return;
    }
    final slot = owner._standbys[successorId];
    if (slot == null ||
        slot.failed ||
        !owner.player.admitsMusicStandby(target)) {
      suspend();
      return;
    }
    final nextDuration = slot.decoder.duration;
    if (nextDuration != null &&
        remainingMs > nextDuration.inMilliseconds / (2 * slot.decoder.speed)) {
      suspend(interrupted: identical(slot, incoming), keepPausedDecoder: true);
      return;
    }
    if (!identical(slot, incoming)) {
      stop();
      incoming = slot;
      final token = _request = Object();
      unawaited(_start(slot, token));
    }
    _watch();
    if (!_started) return;
    if (!slot.decoder.playing ||
        slot.decoder.processingState != ProcessingState.ready) {
      _fallBackToHandoff(slot);
      return;
    }
    final overlap = _overlapSpanMs;
    if (overlap != null && !_canContinueOverlap(slot)) {
      _fallBackToHandoff(slot);
      return;
    }
    _sampleIncomingIfDue(slot);
    if (overlap == null) return;
    final fraction = (1.0 - remainingMs / overlap).clamp(0.0, 1.0);
    if (fraction == 0 && _secondaryGain > 0) {
      // A corrected primary timeline can move behind the actual overlap.
      // Keep the opening already heard for the automatic handoff at EOF.
      _fallBackToHandoff(slot, keepPausedDecoder: true);
      return;
    }
    _primaryGain = 1.0 - fraction;
    _secondaryGain = fraction;
    applyStartVolume();
    _gain(slot.decoder, _secondaryGain);
  }

  void _sampleIncomingIfDue(_StandbyAudio slot) {
    final token = _request;
    if (!_checkNativeProgress || _samplingProgress || token == null) return;
    final now = _progressClock.elapsed;
    final lastRequest = _lastSampleRequest;
    if (lastRequest != null && now - lastRequest < _sampleInterval) return;
    _progressClock.start();
    _lastSampleRequest = now;
    _samplingProgress = true;
    unawaited(_observeIncoming(slot, token, now));
  }

  bool _isPlayingSample(NativePlaybackProgress sample) =>
      sample.isPlaying &&
      sample.playWhenReady &&
      sample.processingState == ProcessingState.ready &&
      sample.suppressionReason == 0 &&
      !sample.seekPending &&
      !sample.hasError;

  Future<NativePlaybackProgress?> _readProgress(_StandbyAudio slot) =>
      slot.decoder
          .getNativePlaybackProgress()
          .timeout(_sampleLimit, onTimeout: () => null)
          .catchError((Object _) => null);

  Future<Duration?> _resumeAfterStalledHandoff(
      _StandbyAudio slot, NativePlaybackProgress previous) async {
    final readTime = Stopwatch()..start();
    final first = await _readProgress(slot);
    if (first == null || !_followsProgress(first, previous)) {
      return previous.position;
    }
    // A buffering decoder can still report the last position it played.
    if (readTime.elapsed >= _sampleLimit || !_isPlayingSample(first)) {
      return first.position;
    }
    await Future<void>.delayed(_sampleInterval);
    readTime.reset();
    final second = await _readProgress(slot);
    if (second == null || !_followsProgress(second, first)) {
      return first.position;
    }
    final stillPlaying = readTime.elapsed < _sampleLimit &&
        _isPlayingSample(second) &&
        second.sampledAtMillis > first.sampledAtMillis &&
        second.position > first.position;
    return stillPlaying ? null : second.position;
  }

  Future<void> _observeIncoming(
      _StandbyAudio slot, Object token, Duration requestedAt) async {
    var sample = await _readProgress(slot);
    // A timed-out platform reply supplies no evidence that the decoder
    // stopped. Recheck the same load once before discarding an active overlap.
    final needsFreshSample = sample == null
        ? _overlapSpanMs != null
        : _progressClock.elapsed - requestedAt >= _sampleLimit;
    if (needsFreshSample &&
        identical(_request, token) &&
        identical(incoming, slot)) {
      requestedAt = _progressClock.elapsed;
      sample = await _readProgress(slot);
    }
    if (!identical(_request, token) || !identical(incoming, slot)) return;
    _samplingProgress = false;
    if (!owner._wantsToPlay ||
        !owner.player.shouldStartPlayback ||
        !slot.decoder.playing ||
        slot.decoder.processingState != ProcessingState.ready) {
      _fallBackToHandoff(slot);
      return;
    }
    final previous = _incomingProgress;
    if (sample == null ||
        _progressClock.elapsed - requestedAt >= _sampleLimit ||
        !_isPlayingSample(sample) ||
        (previous != null &&
            (sample.sourceRevision != previous.sourceRevision ||
                sample.position < previous.position))) {
      if (_overlapSpanMs != null) {
        _fallBackToHandoff(slot);
      } else {
        _incomingProgress = null;
        _incomingAdvancedAt = null;
      }
      return;
    }
    if (previous != null &&
        _overlapSpanMs != null &&
        !_hasRecentIncomingProgress &&
        (sample.sampledAtMillis <= previous.sampledAtMillis ||
            sample.position == previous.position)) {
      _fallBackToHandoff(slot);
      return;
    }
    if (previous != null &&
        sample.sampledAtMillis <= previous.sampledAtMillis) {
      return;
    }
    _incomingProgress = sample;
    if (previous != null && sample.position > previous.position) {
      _incomingAdvancedAt = requestedAt;
      final outgoing = owner.audioPlayer;
      if (_overlapSpanMs == null &&
          outgoing != null &&
          outgoing.playing &&
          outgoing.processingState == ProcessingState.ready) {
        final tail =
            (outgoing.duration ?? owner.state.audioLength) - outgoing.position;
        if (tail > Duration.zero) {
          _overlapSpanMs = tail.inMicroseconds / (1000 * outgoing.speed);
        }
      }
    }
  }

  Future<void> _start(_StandbyAudio slot, Object token) async {
    final entry = slot.entry;
    final decoder = slot.decoder;
    final outgoing = owner.audioPlayer!;
    // Queue planning and actual audible playback are separate admission points.
    // Recheck the account, download proof and selected URI before starting.
    bool current() {
      final successor = owner.player.automaticMusicSuccessor;
      return identical(_request, token) &&
          identical(incoming, slot) &&
          !owner.isClosed &&
          owner._ownsParentPlayback &&
          owner._sourceAdmitted &&
          owner._wantsToPlay &&
          !owner._focusInterrupted &&
          !_ducked &&
          owner.player.shouldStartPlayback &&
          !owner._silenceSkippingOrUpdating &&
          outgoing.playing &&
          outgoing.processingState == ProcessingState.ready &&
          successor != null &&
          playbackQueueId(entry) == playbackQueueId(successor) &&
          owner.player.admitsMusicStandby(successor) &&
          owner.player.musicTransitionModeTo(successor) ==
              SongTransitionMode.crossfade;
    }

    try {
      // A manual reservation or an earlier audible overlap may have owned
      // this decoder while the user changed the streaming default.
      if (slot.holdsAudiblePosition) {
        // A new overlap follows a deliberate seek or a new outgoing source.
        _pauseStandby(slot, keepPosition: false);
      }
      if (entry is Video && !owner._requiresLocalSource(entry)) {
        owner._refreshStandbyQuality(
            slot, MusicStreamingQuality.forDatabase(db));
      }
      final prepared = await slot.ready;
      if (!current() || prepared == null) return;
      final active = await resolveAudioPlaybackSources(
        video: entry is Video ? entry : null,
        offlineVideo: entry is DownloadedVideo ? entry : null,
        openedAudioTrack: owner.player.openedAudioTrack,
        sessionId: 'crossfade:${identityHashCode(slot)}',
        isCurrent: current,
      );
      if (!current() ||
          active == null ||
          !samePreparedAudioSource(prepared, active) ||
          decoder.processingState != ProcessingState.ready ||
          decoder.playbackEvent.errorCode != null) {
        return;
      }
      await owner._setMusicGain(decoder, active.sources.first);
      if (!current()) return;
      final tuning = owner.player.playbackTuningFor(entry, preview: true);
      final pitch = pitchFactorForSemitones(tuning.pitch);
      if (decoder.speed != tuning.speed) await decoder.setSpeed(tuning.speed);
      if (!current()) return;
      if (!kIsWeb &&
          defaultTargetPlatform == TargetPlatform.android &&
          decoder.pitch != pitch) {
        await decoder.setPitch(pitch);
      }
      if (!current()) return;
      if (decoder.volume != 0) await decoder.setVolume(0);
      if (!current()) return;
      final tail =
          (outgoing.duration ?? owner.state.audioLength) - outgoing.position;
      final remainingMs = tail.inMilliseconds / outgoing.speed;
      final nextDuration = decoder.duration;
      // For a short successor, leave room to promote it before its own EOF.
      if (remainingMs <= 0 ||
          nextDuration == null ||
          remainingMs >= nextDuration.inMilliseconds / tuning.speed ||
          (explicitAudioDownloadFingerprint(entry) != null &&
              !slot.matches(entry))) {
        if (current()) stop();
        return;
      }
      // just_audio publishes the user's Play intent before the native decoder
      // starts. Keep the outgoing gain until Android observes real progress.
      if (!_checkNativeProgress) _overlapSpanMs = remainingMs;
      _started = true;
      unawaited(decoder.play().catchError((Object _) {
        if (identical(_request, token)) _fallBackToHandoff(slot);
      }));
    } catch (_) {
      // The ordinary foreground selection owns retry and error reporting.
    }
  }
}
