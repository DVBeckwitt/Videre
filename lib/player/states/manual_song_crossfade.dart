part of 'audio_player.dart';

/// Keeps the playing decoder until the selected one actually advances.
/// A second tap can take over an overlap already in flight. Its outgoing
/// signal includes the previous overlap until that shorter ramp finishes.
class _ManualSongCrossfade {
  final _ManualMusicDecoder selection;
  final AudioPlayer outgoing;
  final BackendPlayback? outgoingRoute;
  final Duration duration;
  final MusicStartupBudget budget;
  final int loadRevision;
  _ManualSongCrossfade? previous;
  final clock = Stopwatch();
  final advancing = Completer<bool>();
  final detector = AudioStallDetector();
  NativePlaybackProgress? lastSample;
  Duration? lastRead;
  StreamSubscription<PlayerException>? errors;
  bool reading = false;
  bool promoted = false;
  bool incomingRouteChecked = false;
  double gain = 0;
  double confirmedUs = 0;
  Duration lastTick = Duration.zero;
  final double previousGain;
  double initialPrimaryGain = 1;
  ({_StandbyAudio slot, double gain, Completer<Duration> heard})? automaticTail;
  bool get immediate => duration == Duration.zero;
  bool silentRetry = false;
  bool adjustingCut = false;
  NativePlaybackProgress? cutoff;
  double get incomingGain {
    if (immediate) return silentRetry ? 0 : 1;
    final attack =
        (clock.elapsedMicroseconds / duration.inMicroseconds).clamp(0.0, .01);
    return gain + (1 - gain) * attack;
  }

  _ManualSongCrossfade(this.selection, this.outgoing, this.outgoingRoute,
      this.duration, this.previous, this.budget)
      : loadRevision = selection.slot.decoder.sourceLoadRevision,
        previousGain = previous?.gain ?? 1;

  AudioPlayer get incoming => selection.slot.decoder;
}

extension _ManualCrossfadePlayback on _SongTransitionPlayback {
  void captureManualReadiness() {
    _tapRevision = owner.player.musicSelectionRequestRevision;
    _readyAtTap = Expando();
    if (owner.settings.state.manualReadyCrossfadeSeconds == 0 &&
        owner.settings.state.manualLoadingCrossfadeSeconds == 0) {
      return;
    }
    for (final slot in owner._standbys.values) {
      final decoder = slot.decoder;
      if (!slot.failed &&
          !slot.holdsAudiblePosition &&
          !decoder.playing &&
          decoder.processingState == ProcessingState.ready &&
          decoder.playbackEvent.errorCode == null) {
        _readyAtTap[slot] = decoder.audioSource;
      }
    }
  }

  Future<bool> startManual(_ManualMusicDecoder request) async {
    final outgoing = owner.audioPlayer;
    if (_tapRevision != owner.player.musicSelectionRequestRevision ||
        outgoing == null ||
        !primaryIsMusic ||
        !outgoing.playing ||
        outgoing.processingState != ProcessingState.ready ||
        !owner._sourceAdmitted ||
        !owner._wantsToPlay ||
        owner._focusInterrupted ||
        _ducked ||
        !owner.player.shouldStartPlayback) {
      return true;
    }
    final decoder = request.slot.decoder;
    final readyAtTap = request.borrowedAdjacent &&
        !request.changedDecoder &&
        decoder.audioSource != null &&
        identical(_readyAtTap[request.slot], decoder.audioSource);
    final settings = owner.settings.state;
    final seconds = readyAtTap
        ? settings.manualReadyCrossfadeSeconds
        : settings.manualLoadingCrossfadeSeconds;
    if (seconds <= 0 && !_checkNativeProgress) return true;
    final budget = MusicStartupBudget.current ??
        owner.player.musicStartupBudgetFor(request.slot.entry) ??
        MusicStartupBudget();
    if (budget.remaining == Duration.zero) {
      request.exhaustedSourceFailure =
          const ManualMusicSourceFailure(MusicStartupBudgetExceeded());
      return false;
    }
    final tuning =
        owner.player.playbackTuningFor(request.slot.entry, preview: true);
    final previous = manualFade;
    final fade = _ManualSongCrossfade(
        request,
        outgoing,
        owner._remainingFormatRoute ?? owner._crossProfileSource?.route,
        Duration(seconds: seconds),
        previous,
        budget);
    if (previous == null) {
      if (seconds > 0) _takeAutomaticMix(fade);
      stop();
    }
    manualFade = fade;
    bool current() =>
        identical(manualFade, fade) &&
        identical(owner._manual, request) &&
        request.inScope;
    try {
      if (decoder.speed != tuning.speed) await decoder.setSpeed(tuning.speed);
      final pitch = pitchFactorForSemitones(tuning.pitch);
      if (current() && _checkNativeProgress && decoder.pitch != pitch) {
        await decoder.setPitch(pitch);
      }
      if (!current() || !request.startupRouteIsCurrent) return false;
      if (budget.remaining == Duration.zero) {
        throw const MusicStartupBudgetExceeded();
      }
      if (fade.immediate) {
        // Off cuts directly to the selected song. Keep the previous decoder
        // and queue alive until the new source actually advances.
        fade.gain = 1;
        _applyManualGain(fade, 1);
      } else if (decoder.volume != 0) {
        await decoder.setVolume(0);
      }
      if (!current() || !request.startupRouteIsCurrent) return false;
      request.changedDecoder = true;
      fade.errors =
          decoder.errorStream.listen((error) => _failManual(fade, error));
      fade.clock.start();
      unawaited(decoder
          .play()
          .catchError((Object error) => _failManual(fade, error)));
      _watch();

      final admitted =
          await Future.any([fade.advancing.future, request.cancelled.future])
              .timeout(budget.remaining, onTimeout: () {
        _failManual(fade, const MusicStartupBudgetExceeded());
        return false;
      });
      return admitted &&
          (current() ||
              fade.silentRetry &&
                  identical(owner._manual, request) &&
                  request.inScope &&
                  request.decoderReady);
    } catch (error) {
      _failManual(fade, error);
      return false;
    } finally {
      if (!current() && identical(manualFade, fade)) _endManual(fade);
    }
  }

  void _failManual(_ManualSongCrossfade fade, Object error) {
    if (!identical(manualFade, fade) || fade.promoted) return;
    fade.selection.exhaustedSourceFailure = ManualMusicSourceFailure(error,
        canTryInstanceFallback: _retryableAudioFailure(error));
    _endManual(fade);
  }

  void refreshManualConsent() {
    for (var fade = manualFade; fade != null; fade = fade.previous) {
      final route = fade.outgoingRoute;
      if (route != null && !audioPlaybackRouteIsCurrent(route)) {
        while (manualFade != null) {
          _endManual(manualFade!);
        }
        break;
      }
    }
  }

  void cancelManual(_ManualMusicDecoder selection) {
    final fade = manualFade;
    if (fade != null &&
        identical(fade.selection, selection) &&
        !fade.promoted) {
      _endManual(fade);
    }
  }

  bool promoteManual(_ManualMusicDecoder? selection) {
    final fade = manualFade;
    if (fade == null ||
        !identical(selection, fade.selection) ||
        !fade.advancing.isCompleted ||
        !fade.incoming.playing) {
      return false;
    }
    fade.promoted = true;
    unawaited(fade.errors?.cancel());
    return true;
  }

  void _takeAutomaticMix(_ManualSongCrossfade fade) {
    // If an automatic intro, outro or overlap is already audible, start
    // from those actual levels. stop() must not snap the old primary to 1.
    fade.initialPrimaryGain = _primaryGain;
    _primaryGain = 1;
    final slot = incoming;
    if (slot == null || !_started || _secondaryGain <= 0) return;
    final id = playbackQueueId(slot.entry);
    if (!identical(owner._standbys[id], slot)) return;
    final heard = Completer<Duration>();
    _interruptedOverlap = (
      sourceRevision: owner._sourceLoadRevision,
      target: _crossfadeTarget(slot.entry),
      position: heard.future,
    );
    owner._standbys.remove(id);
    fade.automaticTail = (slot: slot, gain: _secondaryGain, heard: heard);
    _started = false;
    incoming = null;
  }

  void _releaseAutomaticTail(_ManualSongCrossfade fade) {
    final tail = fade.automaticTail;
    if (tail == null) return;
    fade.automaticTail = null;
    final slot = tail.slot;
    final last = slot.decoder.position;
    if (_checkNativeProgress) {
      tail.heard.complete(
          _readProgress(slot).then((sample) => sample?.position ?? last));
    } else {
      tail.heard.complete(last);
    }
    final id = playbackQueueId(slot.entry);
    final wanted = owner._adjacentEntries[id];
    if (!owner.isClosed &&
        wanted != null &&
        slot.matches(wanted) &&
        !owner._standbys.containsKey(id)) {
      owner._standbys[id] = slot;
      _pauseStandby(slot, keepPosition: true);
    } else {
      _gain(slot.decoder, 0);
      unawaited(owner._pauseAndRetire(slot.decoder));
    }
  }

  void _releaseOutgoing(_ManualSongCrossfade fade) {
    _releaseAutomaticTail(fade);
    final previous = fade.previous;
    fade.previous = null;
    if (previous != null) _releaseOutgoing(previous);
    _gain(fade.outgoing, 0);
    unawaited(owner._pauseAndRetire(fade.outgoing));
  }

  void _endManual(_ManualSongCrossfade fade) {
    unawaited(fade.errors?.cancel());
    if (!fade.advancing.isCompleted) fade.advancing.complete(false);
    if (fade.promoted) {
      manualFade = null;
      _releaseOutgoing(fade);
      _gain(fade.incoming, _ducked ? .5 : 1);
    } else {
      _releaseAutomaticTail(fade);
      manualFade = fade.previous;
      _gain(fade.incoming, 0);
      if (fade.incoming.playing) {
        unawaited(fade.incoming.pause().catchError((Object _) {}));
      }
      if (_outgoingAdmitted(fade)) {
        if (identical(owner.audioPlayer, fade.outgoing)) refreshVolume();
      } else {
        // A revoked account, proxy or companion grant cannot regain audio
        // when a concurrent pending selection is abandoned.
        _gain(fade.outgoing, 0);
        unawaited(fade.outgoing.pause().catchError((Object _) {}));
      }
    }
    if (manualFade == null) _unwatch();
  }

  void _applyManualGain(_ManualSongCrossfade fade, double level) {
    final incomingGain = fade.incomingGain;
    if (!fade.incomingRouteChecked &&
        !fade.promoted &&
        identical(manualFade, fade) &&
        _volumeAt(level * incomingGain, music: true) > 0) {
      if (!fade.selection.startupRouteIsCurrent) {
        _endManual(fade);
        return;
      }
      fade.incomingRouteChecked = true;
    }
    final previous = fade.previous;
    final outgoing = level * (1 - fade.gain);
    final release = (fade.clock.elapsedMicroseconds /
            _SongTransitionPlayback._sampleInterval.inMicroseconds)
        .clamp(0.0, 1.0);
    if (previous != null) {
      // Bring an earlier tail to zero over the first sampling interval. The
      // superseding decoder starts immediately, and a burst of confirmed taps
      // can own at most the new pair plus one briefly retiring decoder.

      previous.gain = fade.previousGain + (1 - fade.previousGain) * release;
      if (release >= 1) {
        _releaseOutgoing(previous);
        fade.previous = null;
        _gain(fade.outgoing, outgoing);
      } else {
        _applyManualGain(previous, outgoing);
      }
    } else {
      final primary =
          fade.initialPrimaryGain + (1 - fade.initialPrimaryGain) * release;
      _gain(fade.outgoing, primary * outgoing);
      if (fade.automaticTail case final tail?) {
        _gain(tail.slot.decoder, tail.gain * (1 - release) * outgoing);
        if (release >= 1) _releaseAutomaticTail(fade);
      }
    }
    _gain(fade.incoming, level * incomingGain);
  }

  void _updateManual(_ManualSongCrossfade fade) {
    if (!fade.clock.isRunning) return;
    if ((!fade.promoted &&
            (!fade.selection.inScope || !_outgoingAdmitted(fade))) ||
        !owner._wantsToPlay ||
        owner._focusInterrupted ||
        owner.player.playbackInterrupted ||
        !owner.player.shouldStartPlayback) {
      _endManual(fade);
      return;
    }
    final now = fade.clock.elapsed;
    final elapsed = now - fade.lastTick;
    fade.lastTick = now;
    if (fade.immediate &&
        !fade.advancing.isCompleted &&
        !fade.silentRetry &&
        now >= const Duration(seconds: 2)) {
      // Let the pending, timeout-bounded read report progress before
      // muting a song that may already be playing.
      if (fade.reading) return;
      unawaited(_restoreDuringStartup(fade));
    }
    if (fade.adjustingCut) return;
    if (_checkNativeProgress) {
      if (!fade.reading &&
          (fade.lastRead == null ||
              now - fade.lastRead! >=
                  _SongTransitionPlayback._sampleInterval)) {
        fade.lastRead = now;
        fade.reading = true;
        unawaited(_sampleManual(fade));
      }
    } else if (fade.incoming.playing &&
        fade.incoming.processingState == ProcessingState.ready) {
      final played = fade.incoming.position - fade.selection.startAt;
      if (played > Duration.zero) {
        fade.confirmedUs = played.inMicroseconds / fade.incoming.speed;
        if (!fade.advancing.isCompleted) fade.advancing.complete(true);
      }
    }

    // Smooth each native increment over mixer ticks. Never spend time for
    // which no playback was observed, even if Dart resumes after a long gap.
    final duration = fade.duration.inMicroseconds;
    if (!fade.immediate) {
      final target = (fade.confirmedUs / duration).clamp(fade.gain, 1.0);
      fade.gain = (fade.gain + elapsed.inMicroseconds / duration)
          .clamp(fade.gain, target);
    }
    _applyManualGain(fade, _ducked ? .5 : 1);
    if (fade.promoted && fade.gain >= 1) _endManual(fade);
  }

  bool _outgoingAdmitted(_ManualSongCrossfade fade) =>
      fade.selection.sameOwnerContext &&
      (fade.outgoingRoute == null ||
          audioPlaybackRouteIsCurrent(fade.outgoingRoute!));

  bool _ownsPendingCut(_ManualSongCrossfade fade) =>
      identical(manualFade, fade) &&
      !fade.promoted &&
      identical(owner._manual, fade.selection) &&
      fade.selection.inScope &&
      _outgoingAdmitted(fade) &&
      owner._wantsToPlay &&
      owner.player.shouldStartPlayback &&
      !owner._focusInterrupted &&
      !owner.player.playbackInterrupted;

  Future<void> _restoreDuringStartup(_ManualSongCrossfade fade) async {
    // A stalled READY source must not mute a working song throughout its
    // network grace period. A paused native snapshot marks the audible cut.
    fade.silentRetry = true;
    fade.adjustingCut = true;
    fade.gain = 0;
    _applyManualGain(fade, _ducked ? .5 : 1);
    try {
      await fade.incoming.pause();
      if (!_ownsPendingCut(fade)) return;
      final previous = fade.lastSample;
      var sample = await _readProgress(fade.selection.slot);
      if (!_ownsPendingCut(fade)) return;
      if (sample == null &&
          !fade.budget.finished &&
          fade.budget.remaining > Duration.zero &&
          fade.selection.providerCanSeek != false &&
          fade.incoming.sourceLoadRevision == fade.loadRevision) {
        // A lost channel reply need not discard a paused, still-owned song.
        sample = await _readProgress(fade.selection.slot);
        if (!_ownsPendingCut(fade)) return;
      }
      if (fade.budget.finished || fade.budget.remaining == Duration.zero) {
        _failManual(fade, const MusicStartupBudgetExceeded());
        return;
      }
      if (sample == null ||
          sample.hasError ||
          sample.seekPending ||
          (sample.processingState != ProcessingState.ready &&
              sample.processingState != ProcessingState.buffering) ||
          sample.isPlaying ||
          sample.playWhenReady ||
          fade.incoming.sourceLoadRevision != fade.loadRevision ||
          (previous != null && !_followsProgress(sample, previous)) ||
          fade.selection.providerCanSeek == false) {
        // Missing observations cannot establish a safe position to rewind.
        fade.selection.terminalSourceFailure = ManualMusicSourceFailure(
            StateError('Could not verify selected audio startup'));
        _endManual(fade);
        return;
      }
      fade.cutoff = sample;
      fade.lastSample = null;
      fade.detector.reset(forgetProgress: true);
      unawaited(fade.incoming
          .play()
          .catchError((Object error) => _failManual(fade, error)));
    } catch (error) {
      _failManual(fade, error);
    } finally {
      fade.adjustingCut = false;
    }
  }

  Future<void> _finishSilentCut(_ManualSongCrossfade fade) async {
    fade.adjustingCut = true;
    try {
      await fade.incoming.pause();
      if (!_ownsPendingCut(fade)) return;
      if (fade.incoming.sourceLoadRevision != fade.loadRevision) {
        _failManual(fade, StateError('Selected audio source changed'));
        return;
      }
      await fade.incoming.seek(fade.cutoff!.position);
      if (!_ownsPendingCut(fade)) return;
      // The decoder proved advancement while the old song was audible.
      // The ordinary paused READY handoff can now resume at the exact cutoff.
      fade.selection.audibleCutoff = fade.cutoff!.position;
      manualFade = fade.previous;
      unawaited(fade.errors?.cancel());
      if (manualFade == null) _unwatch();
      fade.advancing.complete(true);
    } catch (error) {
      _failManual(fade, error);
    } finally {
      fade.adjustingCut = false;
    }
  }

  Future<void> _sampleManual(_ManualSongCrossfade fade) async {
    final sample = await _readProgress(fade.selection.slot);
    fade.reading = false;
    if (!identical(manualFade, fade) || fade.adjustingCut) return;
    final previous = fade.lastSample;
    if (sample == null) {
      // A missing reply contributes no progress. For a direct cut, the
      // next native timestamp still bounds the gap to the last valid read.
      if (!fade.immediate) fade.lastSample = null;
      fade.detector.reset();
      return;
    }
    fade.lastSample = sample;
    if (fade.cutoff case final cutoff?
        when sample.sourceRevision != cutoff.sourceRevision) {
      _failManual(fade, StateError('Selected audio source changed'));
      return;
    }
    if (!fade.promoted &&
        fade.detector.observe(sample, eligible: true, watchStartup: true)) {
      _failManual(fade, const _MusicStartupStall());
      return;
    }
    if (!_isPlayingSample(sample) ||
        previous == null ||
        !_isPlayingSample(previous) ||
        !_followsProgress(sample, previous) ||
        sample.sampledAtMillis <= previous.sampledAtMillis ||
        sample.position <= previous.position) {
      return;
    }
    final intervalUs =
        (sample.sampledAtMillis - previous.sampledAtMillis) * 1000;
    // A position jump (seek, skip-silence, or stale reply) cannot advance
    // the mix by more than the actual time separating fresh native samples.
    final mediaUs = (sample.position - previous.position).inMicroseconds;
    final playedUs = mediaUs / fade.incoming.speed;
    if (intervalUs > _SongTransitionPlayback._sampleLimit.inMicroseconds) {
      // Off has no ramp to time. A delayed poll can still prove playback
      // before the cut's stall deadline, provided the playhead kept pace.
      if (!fade.immediate ||
          intervalUs > const Duration(seconds: 2).inMicroseconds ||
          playedUs < _SongTransitionPlayback._sampleInterval.inMicroseconds ||
          playedUs >
              intervalUs + const Duration(milliseconds: 20).inMicroseconds) {
        return;
      }
    }
    fade.confirmedUs += playedUs.clamp(0, intervalUs);
    if (!fade.advancing.isCompleted) {
      if (fade.silentRetry) {
        await _finishSilentCut(fade);
      } else {
        fade.advancing.complete(true);
      }
    }
  }
}
