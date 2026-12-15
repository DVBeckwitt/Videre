part of 'player.dart';

class _MusicUploadChoice {
  final Video original;
  final List<Video> choices;
  final int generation;
  final Completer<Video?>? staged;

  _MusicUploadChoice(this.original, this.choices, this.generation, this.staged);
}

PlaybackFailureReason? musicUploadFailureReasonFor(
        MusicAlternateUploadStatus status) =>
    switch (status) {
      MusicAlternateUploadStatus.exhausted =>
        PlaybackFailureReason.uploadUnavailable,
      MusicAlternateUploadStatus.choose =>
        PlaybackFailureReason.chooseMusicUpload,
      MusicAlternateUploadStatus.blockedOrigin =>
        PlaybackFailureReason.separateMediaHost,
      MusicAlternateUploadStatus.rateLimited =>
        PlaybackFailureReason.rateLimited,
      MusicAlternateUploadStatus.instanceUnavailable =>
        PlaybackFailureReason.instanceUnavailable,
      _ => null,
    };

extension _MusicUploadRecovery on PlayerCubit {
  bool _sameReleaseRecording(Video original, Video choice) =>
      MusicLearningRecording.of(original)
          .matches(MusicLearningRecording.of(choice));

  Video _requestedMusicPerformance(Video original) =>
      switch (original.playbackSourceId) {
        MusicAlternateUpload(original: final requested?) => requested,
        _ => original,
      };

  bool _canBrowseMusicPerformances(Video original) {
    if (!state.isAudio ||
        state.currentQueueId == null ||
        _sessionTransitionPending ||
        _playlistKeepsPlaybackOnOrigin(state.currentQueueId) ||
        !_currentPlaybackSource(original) ||
        _profileDatabase.profileId != db.profileId ||
        NetworkProxy.instance.isChanging) {
      return false;
    }
    final active = state.currentlyPlaying!;
    final route = active.backendPlayback ?? active.playbackConnection;
    final requested = _requestedMusicPerformance(active);
    return canFindMusicVersions(active) &&
        route?.isAdmitted(db) != false &&
        isKnownPublicRecording(requested) &&
        musicVideoAllowed(active) &&
        (identical(active, requested) || musicVideoAllowed(requested));
  }

  Future<bool> _playMusicPerformance(
      Video original, Video performance, String occurrenceId) async {
    final route = performance.playbackConnection;
    bool admissible() =>
        state.currentQueueId == occurrenceId &&
        _canBrowseMusicPerformances(original) &&
        canSelectMusicVersion(performance, db);
    if (!admissible() ||
        route == null ||
        musicTimelineId(original) == performance.videoId) {
      return false;
    }
    final requested = _requestedMusicPerformance(state.currentlyPlaying!);
    _cancelMusicSelection();
    final selection = _musicSelectionRequestRevision;
    final proxy = NetworkProxy.instance.revision;
    final intent = _transportIntentRevision;
    bool current() =>
        admissible() &&
        selection == _musicSelectionRequestRevision &&
        proxy == NetworkProxy.instance.revision;
    final selected = await db.getCurrentlySelectedServer();
    if (!current() || !route.matchesPlaybackConnection(db, selected)) {
      return false;
    }
    final playback = MusicAlternateUpload(performance,
            confident: true,
            sameRecording: _sameReleaseRecording(requested, performance),
            userSelected: true,
            allowSavingMatch: false)
        .playbackFor(requested);
    try {
      final switched = await _switchMusicUpload(original, playback,
          active: current,
          position: () => Duration.zero,
          play: () => intent == _transportIntentRevision || intendsPlayback);
      return switched &&
          state.currentQueueId == occurrenceId &&
          state.currentlyPlaying?.playbackSourceId == playback.playbackSourceId;
    } on MusicAlternateUploadResult {
      return false;
    }
  }

  Future<MusicAlternateUploadStatus> _findSkippedMusicVersion(
      String id, String videoId,
      {PlaylistReference? playlist,
      required Future<Video?> Function(List<Video>) choose,
      required bool Function() isCurrent}) async {
    const cancelled = MusicAlternateUploadStatus.cancelled;
    bool target() =>
        isCurrent() &&
        isSkippedMusicVersionTarget(id, videoId, playlist: playlist);
    if (!target() || _sessionTransitionPending) return cancelled;
    _cancelMusicSelection();
    final entry = _queueEntry(id) as Video;
    final request = _musicSelectionRequestRevision;
    final generation = _videoSwitchGeneration;
    final proxy = NetworkProxy.instance.revision;
    bool current() =>
        target() &&
        request == _musicSelectionRequestRevision &&
        generation == _videoSwitchGeneration &&
        identical(entry, _queueEntry(id)) &&
        !NetworkProxy.instance.isChanging &&
        proxy == NetworkProxy.instance.revision;
    try {
      final result = await musicCatalogService.findAlternateUploads(entry,
          isCurrent: current);
      if (!current()) return cancelled;
      final choices = switch (result.status) {
        MusicAlternateUploadStatus.ready when result.automatic != null => [
            result.automatic!
          ],
        MusicAlternateUploadStatus.choose => result.choices,
        _ => null,
      };
      if (choices == null) return result.status;
      if (choices.isEmpty) return MusicAlternateUploadStatus.exhausted;
      final choice = await choose(choices);
      if (!current() ||
          choice == null ||
          !choices.any((offered) => identical(offered, choice)) ||
          choice.playbackConnection?.isAdmitted(db) != true ||
          !musicVideoAllowed(entry) ||
          !musicVideoAllowed(choice)) {
        return cancelled;
      }
      final alternate = MusicAlternateUpload(choice,
              userSelected: true,
              sameRecording: result.status == MusicAlternateUploadStatus.ready
                  ? result.sameRecording
                  : _sameReleaseRecording(entry, choice),
              confident: result.status == MusicAlternateUploadStatus.ready)
          .playbackFor(entry);
      final played = state.currentQueueId == id
          ? await _switchMusicUpload(entry, alternate,
              active: current, position: () => Duration.zero, play: () => true)
          : await _selectQueueOccurrence(id,
              alternate: (video: alternate, current: current));
      return played ? MusicAlternateUploadStatus.ready : cancelled;
    } catch (error) {
      return current() ? classifyMusicAlternateFailure(error) : cancelled;
    }
  }

  void _clearMusicUploadChoice() {
    final staged = _alternateChoice?.staged;
    _alternateChoice = null;
    if (_alternateChoices.value.isNotEmpty) _alternateChoices.value = const [];
    if (staged != null && !staged.isCompleted) staged.complete(null);
  }

  void _offerMusicUploadChoices(Video original, List<Video> choices,
      {Completer<Video?>? staged}) {
    _clearMusicUploadChoice();
    final offered = List<Video>.unmodifiable(choices);
    _alternateChoice =
        _MusicUploadChoice(original, offered, _videoSwitchGeneration, staged);
    _alternateChoices.value = offered;
  }

  /// A choice belongs to the exact foreground request that offered it.
  Future<void> _playAlternateMusicUpload(Video choice) async {
    final pending = _alternateChoice;
    final route = choice.playbackConnection;
    if (pending == null ||
        route == null ||
        !pending.choices.any((candidate) => identical(candidate, choice))) {
      return;
    }
    if (isClosed || !identical(pending, _alternateChoice)) return;
    if (_isDisposing ||
        _switchingProfile ||
        NetworkProxy.instance.isChanging ||
        pending.generation != _videoSwitchGeneration ||
        _playlistKeepsPlaybackOnOrigin(playbackQueueId(pending.original)) ||
        !route.isAdmitted(db) ||
        !musicVideoAllowed(pending.original) ||
        !musicVideoAllowed(choice)) {
      _clearMusicUploadChoice();
      return;
    }
    final staged = pending.staged;
    final playback = MusicAlternateUpload(choice,
            userSelected: true,
            sameRecording: _sameReleaseRecording(pending.original, choice))
        .playbackFor(pending.original);
    if (staged != null) {
      staged.complete(playback);
      _clearMusicUploadChoice();
      return;
    }
    if (state.currentQueueId != playbackQueueId(pending.original)) return;
    _clearMusicUploadChoice();
    final selection = _musicSelectionRequestRevision;
    final intent = _transportIntentRevision;
    bool active() =>
        !_playlistKeepsPlaybackOnOrigin(playbackQueueId(pending.original)) &&
        _currentPlaybackSource(pending.original) &&
        selection == _musicSelectionRequestRevision &&
        state.isAudio;
    try {
      await _switchMusicUpload(pending.original, playback,
          active: active,
          position: () => state.position,
          prepareWithDecoder: state.isPlaying,
          play: () => intent == _transportIntentRevision || intendsPlayback);
    } on MusicAlternateUploadResult catch (failure) {
      if (active()) {
        setEvent(MediaEvent(
            state: MediaState.error,
            value: musicUploadFailureReasonFor(failure.status)));
      }
    }
  }

  /// Reuse the silent selection decoder when the player already owns one.
  /// A native open confirms the alternate before it replaces this occurrence.
  Future<bool> _switchMusicUpload(
    Video original,
    Video alternate, {
    required bool Function() active,
    required Duration Function() position,
    required bool Function() play,
    bool prepareWithDecoder = true,
    bool preserveAutoplay = false,
  }) async {
    final match = alternate.playbackSourceId;
    final differentTimeline = match is MusicAlternateUpload &&
        !match.sameRecording &&
        musicTimelineId(original) != musicTimelineId(alternate);
    Duration openingPosition() =>
        differentTimeline ? Duration.zero : position();
    final preparer = prepareWithDecoder ? manualMusicPreparer : null;
    _PreparedMusicSelection? prepared;
    if (preparer != null) {
      final start = openingPosition();
      final intent = _transportIntentRevision;
      bool inScope() =>
          active() ||
          (isCommittingMusicSelection &&
              identical(state.currentlyPlaying?.playbackSourceId,
                  alternate.playbackSourceId));
      try {
        final ready = await preparer.prepareMusicSelection(
            alternate, start, inScope,
            skipDownload: true);
        if (!active()) return false;
        if (!ready) {
          throw const MusicAlternateUploadResult(
              MusicAlternateUploadStatus.instanceUnavailable);
        }
      } on ManualMusicSourceFailure catch (failure) {
        if (failure.failedRemoteSource case final attempted?
            when active() &&
                intent == _transportIntentRevision &&
                intendsPlayback &&
                !playbackInterrupted) {
          _recordTerminalMusicPlayability(
              alternate, attempted.route, failure.cause,
              quality: attempted.quality);
        }
        throw MusicAlternateUploadResult(
            classifyMusicAlternateFailure(failure.cause),
            failure: failure.cause);
      }
      prepared = (
        entry: alternate,
        position: openingPosition(),
        savedSponsors: const [],
        initialSkip: null
      );
    }
    if (!active()) return false;
    await _switchToVideo(original,
        automatic:
            preserveAutoplay && _automaticMusicSwitch == _musicSwitchEpoch,
        resolvedVideo: alternate,
        preparedMusic: prepared,
        startAt: openingPosition(),
        playing: play(),
        retainOnFailure: true);
    return true;
  }

  Future<Video?> _alternateAfterFailure(
    Video original,
    Object error, {
    required bool Function() active,
    bool stagedChoice = false,
    Server? expectedServer,
  }) async {
    final prior = original.playbackSourceId;
    final matched = prior is MusicAlternateUpload ? prior : null;
    final requested = matched?.original ?? original;
    final route = requested.playbackConnection ?? requested.backendPlayback;
    final temporary = isTemporaryMusicMediaFailure(error) ||
        matched?.allowSavingMatch == false;
    final failedRoute = original.playbackConnection ?? original.backendPlayback;
    final intent = _transportIntentRevision;
    if (temporary &&
        (failedRoute == null ||
            !failedRoute.isAdmitted(db) ||
            failedRoute.isInstanceFallback ||
            failedRoute.manualSelection ||
            failedRoute.activityRoute?.isPlaybackChoice == true ||
            failedRoute.server.gatewayEnabled ||
            !isKnownPublicRecording(original) ||
            !intendsPlayback ||
            playbackInterrupted)) {
      throw error;
    }
    bool inScope() =>
        active() && !_playlistKeepsPlaybackOnOrigin(playbackQueueId(original));
    if (!inScope() ||
        skipAlternateMusicUpload ||
        !PlayerCubit.supportsPlaybackBackup(requested) ||
        requested.musicMetadata == null ||
        route?.isInstanceFallback == true ||
        classifyMusicAlternateFailure(error) !=
            MusicAlternateUploadStatus.exhausted) {
      throw error;
    }
    bool current() =>
        inScope() &&
        !skipAlternateMusicUpload &&
        (!temporary ||
            (intent == _transportIntentRevision &&
                intendsPlayback &&
                !playbackInterrupted &&
                failedRoute!.isAdmitted(db)));
    final MusicAlternateUploadResult result;
    if (matched != null) {
      // A user-chosen version and an exhausted ranked page never search again.
      final cursor = matched.remainingCandidates;
      if (cursor == null || !matched.confident) {
        throw const MusicAlternateUploadResult(
            MusicAlternateUploadStatus.exhausted);
      }
      result = await cursor.next(current);
    } else {
      final restored = await _recoverOriginalMusicVersion(
          original, error, expectedServer ?? route?.preferredServer, current);
      if (restored != null || !current()) return restored;
      result = await musicCatalogService.prepareAlternateUpload(requested,
          expectedServer: temporary
              ? failedRoute!.server
              : expectedServer ?? route?.preferredServer,
          isCurrent: current);
    }
    if (!inScope()) return null;
    if (skipAlternateMusicUpload) throw error;
    if (result.automatic case final alternate?
        when !result.sameRecording &&
            (!isKnownPublicRecording(requested) ||
                !isKnownPublicRecording(alternate))) {
      throw error;
    }
    if (temporary) {
      if (!current()) return null;
      // Keep recovery on the same connection and continue its bounded page
      // only through verified recordings. This failure cannot save a match.
      final alternate = result.automatic;
      final connection =
          alternate?.playbackConnection ?? alternate?.backendPlayback;
      if (result.status != MusicAlternateUploadStatus.ready ||
          alternate == null ||
          !isKnownPublicRecording(alternate) ||
          connection == null ||
          !connection.isAdmitted(db) ||
          !connection.matchesConnection(failedRoute!.server)) {
        throw error;
      }
      return MusicAlternateUpload(alternate,
              confident: true,
              sameRecording: result.sameRecording,
              allowSavingMatch: false,
              remainingCandidates: result.remainingCandidates)
          .playbackFor(requested);
    }
    if (result.status == MusicAlternateUploadStatus.ready &&
        result.automatic != null) {
      return MusicAlternateUpload(result.automatic!,
              confident: true,
              sameRecording: result.sameRecording,
              remainingCandidates: result.remainingCandidates)
          .playbackFor(requested);
    }
    if (stagedChoice &&
        result.status == MusicAlternateUploadStatus.choose &&
        result.choices.isNotEmpty) {
      final completion = Completer<Video?>();
      _preparingSelectedSong = false;
      if (_musicEndWait == _MusicEndWait.selection) _releaseMusicEndWait();
      _offerMusicUploadChoices(requested, result.choices, staged: completion);
      final chosen = await completion.future;
      if (active() && chosen != null) {
        _preparingSelectedSong = true;
        return chosen;
      }
      if (active()) throw result;
      return null;
    }
    throw result;
  }

  /// Called only after this decoder's normal recovery has ended.
  Future<bool> _recoverMusicUpload(Video source, Object error,
      {required bool Function() isCurrent, Duration? position}) async {
    final before = state.position;
    final selection = _musicSelectionRequestRevision;
    final traversing = canSkipUnavailablePlaylistOccurrence;
    bool active() =>
        isCurrent() &&
        !_playlistKeepsPlaybackOnOrigin(playbackQueueId(source)) &&
        (!traversing ||
            (canSkipUnavailablePlaylistOccurrence &&
                intendsPlayback &&
                !playbackInterrupted)) &&
        _currentPlaybackSource(source) &&
        state.isAudio &&
        selection == _musicSelectionRequestRevision &&
        !_preparingSelectedSong &&
        !hasStagedAlternateMusicUploadChoice;
    if (!active()) return false;
    _musicUploadFailure = null;
    try {
      var failed = source;
      var cause = error;
      while (active()) {
        final alternate =
            await _alternateAfterFailure(failed, cause, active: active);
        if (alternate == null || !active()) return false;
        try {
          return await _switchMusicUpload(source, alternate,
              preserveAutoplay: true,
              active: active,
              position: () => state.position == before
                  ? position ?? before
                  : state.position,
              play: () => intendsPlayback);
        } on MusicAlternateUploadResult catch (failure) {
          if (failure.status != MusicAlternateUploadStatus.exhausted ||
              failure.failure == null ||
              alternate.playbackSourceId is! MusicAlternateUpload) {
            rethrow;
          }
          failed = alternate;
          cause = failure.failure!;
        }
      }
      return false;
    } catch (failure) {
      if (!active()) return false;
      if (failure is MusicAlternateUploadResult) {
        _musicUploadFailure = musicUploadFailureReasonFor(failure.status);
        if (failure.status == MusicAlternateUploadStatus.choose) {
          _offerMusicUploadChoices(source, failure.choices);
        }
      } else if (source.playbackSourceId is MusicAlternateUpload) {
        _musicUploadFailure =
            musicUploadFailureReasonFor(classifyMusicAlternateFailure(failure));
      }
      return false;
    }
  }

  Future<Video?> _resolvePlaybackVideo(Video video,
      {required bool audio,
      required bool Function() active,
      bool retainOnFailure = false,
      bool stagedChoice = false,
      bool queueTraversal = false,
      bool Function()? canFindAlternate,
      BackendPlayback? backendRequest,
      bool Function(Video)? reserveInstanceFallback,
      void Function(DownloadPlaybackSource)? onPrepared,
      void Function(BackendPlayback)? onBackendRequest,
      VoidCallback? onRetry}) {
    Future<Video?> resolve() => _resolveSelectedPlaybackVideo(video,
        audio: audio,
        active: active,
        retainOnFailure: retainOnFailure,
        stagedChoice: stagedChoice,
        queueTraversal: queueTraversal,
        canFindAlternate: canFindAlternate,
        backendRequest: backendRequest,
        reserveInstanceFallback: reserveInstanceFallback,
        onPrepared: onPrepared,
        onBackendRequest: onBackendRequest,
        onRetry: onRetry);
    return audio
        ? _withMusicStartupBudget(video, resolve, resume: retainOnFailure)
        : resolve();
  }

  Future<Video?> _resolveSelectedPlaybackVideo(Video video,
      {required bool audio,
      required bool Function() active,
      bool retainOnFailure = false,
      bool stagedChoice = false,
      bool queueTraversal = false,
      bool Function()? canFindAlternate,
      BackendPlayback? backendRequest,
      bool Function(Video)? reserveInstanceFallback,
      void Function(DownloadPlaybackSource)? onPrepared,
      void Function(BackendPlayback)? onBackendRequest,
      VoidCallback? onRetry}) async {
    final intent = _transportIntentRevision;
    if (backendRequest == null &&
        video.watchSource?.isProvisionalPlaylistOrigin == true) {
      final verified = await _verifyPlaylistPlaybackVideo(video, active);
      if (verified == null) return null;
      video = verified;
    }
    final tap =
        audio && video.musicMetadata != null ? _originatingMusicTap : null;
    if (tap?.instanceChoice case final choice?) {
      final selection = tap!;
      if (!selection.current ||
          video.videoId != choice.video.videoId ||
          video.watchSource != null ||
          !_isInstanceChoiceCandidate(video)) {
        return null;
      }
      bool current() => active() && selection.current;
      try {
        final route = ActivityInstanceRoute.forPlaybackChoice(
            db, InstanceActivity.music, choice.server);
        final request = _playbackChoiceRequest(route);
        selection.trackNadekoAttempt(
            video, choice.server, RecordingFailureStage.metadata);
        // The refused decoder had freshly resolved public metadata. A Music
        // row may still carry unknown visibility before that resolution.
        return await _resolveOriginalPlaybackVideo(
            _withoutPlaybackSource(video.copyWith(isListed: true)),
            audio: audio,
            active: current,
            backendRequest: request,
            preserveWatchDetails: false);
      } catch (error) {
        if (current()) {
          selection.recordFailure(
              choice.video,
              RecordingPlaybackFailure(
                  error: error,
                  instance: choice.server,
                  stage: RecordingFailureStage.metadata));
        }
        rethrow;
      }
    }
    if (tap?.backupAttempt case final backup?) {
      if (!tap!.current ||
          video.videoId != backup.videoId ||
          !isKnownPublicRecording(video)) {
        return null;
      }
      try {
        final request = backup.primaryRequest;
        final alternate = await service.fetchRecordingOnSavedBackup(
            video.copyWith(playbackConnection: request),
            primary: request.preferredServer,
            target: backup.target,
            isCurrent: () => active() && tap.current);
        if (alternate != null) return alternate;
        if (!active() || !tap.current) return null;
        throw StateError('The saved recording backup is unavailable.');
      } catch (error) {
        if (active() && tap.current) {
          tap.recordFailure(
              video,
              RecordingPlaybackFailure(
                  error: error,
                  instance: backup.target,
                  stage: RecordingFailureStage.metadata));
        }
        rethrow;
      }
    }
    BackendPlayback? attempt;
    try {
      final resolved = await _resolveOriginalPlaybackVideo(video,
          audio: audio,
          active: active,
          retainOnFailure: retainOnFailure,
          backendRequest: backendRequest,
          reserveInstanceFallback: reserveInstanceFallback,
          onPrepared: onPrepared,
          onRetry: onRetry, onBackendRequest: (request) {
        attempt = request;
        if (tap?.current == true && active()) {
          tap!.trackNadekoAttempt(
              video, request.server, RecordingFailureStage.metadata);
        }
        onBackendRequest?.call(request);
      });
      if (resolved != null && tap?.current == true && active()) {
        final route = resolved.playbackConnection ?? resolved.backendPlayback;
        tap!.trackNadekoAttempt(
            resolved, route?.server, RecordingFailureStage.audio);
      }
      return resolved;
    } catch (error) {
      if (!audio || video.musicMetadata == null || backendRequest != null) {
        rethrow;
      }
      if (tap != null &&
          tap.current &&
          active() &&
          (!isUnavailableMusicVideo(error) ||
              isNadekoPlaybackOrigin(attempt?.server))) {
        final selected = settings.appCubit.state.server;
        final primary = attempt?.server ??
            (isNadekoPlaybackOrigin(selected) ? null : selected);
        tap.recordFailure(
            video,
            RecordingPlaybackFailure(
                error: error,
                instance: primary,
                stage: RecordingFailureStage.metadata,
                reason: musicUploadFailureReasonFor(
                    classifyMusicAlternateFailure(error))));
        final request = attempt;
        if (request != null &&
            canOfferRecordingBackupFor(error) &&
            isKnownPublicRecording(video) &&
            PlayerCubit.supportsPlaybackBackup(video)) {
          final target = await service.savedRecordingBackupFor(request,
              activity: InstanceActivity.music, videoId: video.videoId);
          if (target != null && tap.current && active()) {
            tap.offeredBackup = (
              videoId: video.videoId,
              primaryRequest: request,
              target: target
            );
          }
        }
      }
      bool maySearch() =>
          active() &&
          (canFindAlternate?.call() ?? true) &&
          (!queueTraversal ||
              (canSkipUnavailablePlaylistOccurrence &&
                  intendsPlayback &&
                  !playbackInterrupted &&
                  !skipAlternateMusicUpload));
      if (!maySearch()) rethrow;
      final Video? alternate;
      try {
        alternate = await _alternateAfterFailure(video, error,
            active: maySearch,
            stagedChoice: stagedChoice,
            expectedServer: attempt?.preferredServer);
      } on MusicAlternateUploadResult catch (result) {
        final route = attempt;
        if (result.status == MusicAlternateUploadStatus.exhausted &&
            route != null &&
            isUnavailableMusicVideo(error) &&
            maySearch() &&
            intent == _transportIntentRevision &&
            intendsPlayback &&
            !playbackInterrupted) {
          _recordTerminalMusicPlayability(video, route, error);
        }
        rethrow;
      }
      if (alternate == null && active()) rethrow;
      return alternate;
    }
  }
}
