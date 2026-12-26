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
  // A saved row identifies the requested song. A stream chosen for one play
  // must never become the identity used by the next tap or queue occurrence.
  bool _dynamicMusicRow(Video song) {
    final music = song.musicMetadata;
    if (music == null ||
        music.versionOrigin?.manual == true ||
        song.hasRestrictedWatchVisibility ||
        song.watchSource != null ||
        song.liveNow == true ||
        song.isUpcoming == true ||
        skipAlternateMusicUpload ||
        !PlayerCubit.supportsPlaybackBackup(song) ||
        !musicVideoAllowed(song) ||
        _playlistKeepsPlaybackOnOrigin(playbackQueueId(song))) {
      return false;
    }
    // The first entry is prepared before the incoming playlist is installed.
    return song.queueEntryId?.startsWith('playlist:') == true ||
        _playlistEntries.containsKey(playbackQueueId(song)) ||
        MusicLibraryService.forProfile(db, _profileDatabase.profileId)
            .isLiked(song.videoId);
  }

  Future<MusicAlternateUploadResult?>? _findSavedSong(
      Video song, BackendPlayback route, bool Function() active,
      {bool unavailable = false}) {
    if (!_dynamicMusicRow(song) ||
        route.isInstanceFallback ||
        route.manualSelection ||
        route.activityRoute?.isPlaybackChoice == true ||
        !route.isAdmitted(db) ||
        !active()) {
      return null;
    }
    final history = MusicAvailabilityHistory.forConnection(db, route.server);
    final preference =
        MusicRecommendationPlayability.forProfile(db, db.profileId)
            .preferenceFor(song, route);
    if (!unavailable &&
        preference != MusicPlayabilityPreference.rejected &&
        !history.recentlyMissing(song.videoId) &&
        (song.musicMetadata!.isArtTrack ||
            song.isStockArtTrack ||
            history.recentlyPlayed(song.videoId) ||
            preference == MusicPlayabilityPreference.played ||
            preference == MusicPlayabilityPreference.verifiedOpening)) {
      return null;
    }
    final owner = _profileDatabase;
    bool current() =>
        active() &&
        !_switchingProfile &&
        !isClosed &&
        identical(owner, _profileDatabase) &&
        owner.profileId == db.profileId &&
        route.isAdmitted(db) &&
        !skipAlternateMusicUpload;
    Future<MusicAlternateUploadResult?> lookup() async {
      try {
        final result = await musicCatalogService.prepareSavedSong(
            song.copyWith(playbackConnection: route, backendPlayback: null),
            expectedServer: route.server,
            isCurrent: current);
        return current() ? result : null;
      } catch (error) {
        // An optional lookup cannot make a working original unplayable.
        log.fine('Saved song lookup unavailable (${error.runtimeType})');
        return null;
      }
    }

    return lookup();
  }

  Future<Video?> _useSavedSongMatch(
      Video song,
      Video? original,
      Future<MusicAlternateUploadResult?> lookup,
      bool Function() current) async {
    final initial = original?.playbackConnection ?? original?.backendPlayback;
    if (original != null &&
        (initial == null ||
            initial.isInstanceFallback ||
            !initial.isAdmitted(db) ||
            original.hasRestrictedWatchVisibility ||
            original.watchSource != null ||
            original.isStockArtTrack ||
            original.musicMetadata?.isArtTrack == true)) {
      return original;
    }
    // Give search and verification the duration of the ordinary metadata
    // request. Only a missing recording needs to wait for the full lookup.
    final result = original == null
        ? await lookup
        : await lookup.timeout(const Duration(milliseconds: 600),
            onTimeout: () => null);
    final upload = result?.automatic;
    final route = upload?.playbackConnection ?? upload?.backendPlayback;
    // An import may have no duration or a stale duration. Recheck against
    // what the selected instance just supplied before using the other upload.
    final seconds = original?.lengthSeconds;
    if (!current() ||
        result == null ||
        result.status != MusicAlternateUploadStatus.ready ||
        !result.sameRecording ||
        upload == null ||
        !isKnownPublicRecording(upload) ||
        !musicVideoAllowed(upload) ||
        route == null ||
        !route.isAdmitted(db) ||
        (initial != null && !initial.matchesConnection(route.server)) ||
        (seconds != null &&
            seconds > 0 &&
            ((upload.lengthSeconds ?? 0) - seconds).abs() > 5)) {
      return original;
    }

    // A matching detail can still fail in Media3. Keep the already resolved
    // original ahead of the rest of this one bounded page for decoder retry.
    final rest = result.remainingCandidates;
    final fallback = original == null
        ? rest
        : MusicAlternateUploadCursor((active) async {
            if (!active() ||
                !initial!.isAdmitted(db) ||
                !musicVideoAllowed(original)) {
              return const MusicAlternateUploadResult(
                  MusicAlternateUploadStatus.cancelled);
            }
            return MusicAlternateUploadResult(MusicAlternateUploadStatus.ready,
                automatic: original, remainingCandidates: rest);
          });
    return MusicAlternateUpload(upload,
            confident: true, remainingCandidates: fallback)
        .playbackFor(original ?? song);
  }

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
    MusicAlternateUploadCursor? recoveryPage,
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
      result = await cursor.next(current, allowOtherPerformances: !temporary);
    } else {
      final chartEquivalents = MusicChartPreparation.forProfile(
              db, settings.appCubit.state.profileId, musicCatalogService)
          .recoveryEquivalents(requested);
      if (chartEquivalents != null) {
        // A chart selection already verified the recording identity. Resolve
        // fresh media on the admitted route, then retain the queue occurrence
        // through the ordinary alternate-upload cursor. Never substitute
        // a different performance from this prepared chart selection.
        var index = 0;
        Future<MusicAlternateUploadResult> next(bool Function() active) async {
          while (active() && index < chartEquivalents.length) {
            final candidate = chartEquivalents[index++];
            try {
              final playable = await _resolveOriginalPlaybackVideo(candidate,
                  audio: true,
                  active: active,
                  backendRequest: temporary ? failedRoute : route);
              if (!active()) break;
              if (playable == null ||
                  !isKnownPublicRecording(playable) ||
                  isGenreRecordingCollection(playable)) {
                continue;
              }
              return MusicAlternateUploadResult(
                MusicAlternateUploadStatus.ready,
                automatic: playable,
                remainingCandidates: index < chartEquivalents.length
                    ? MusicAlternateUploadCursor(next)
                    : null,
              );
            } catch (failure) {
              if (classifyMusicAlternateFailure(failure) !=
                  MusicAlternateUploadStatus.exhausted) {
                rethrow;
              }
            }
          }
          return const MusicAlternateUploadResult(
              MusicAlternateUploadStatus.exhausted);
        }

        result = await next(current);
      } else {
        final restored = await _recoverOriginalMusicVersion(
            original, error, expectedServer ?? route?.preferredServer, current);
        if (restored != null || !current()) return restored;
        if (recoveryPage != null) {
          result = await recoveryPage.next(current,
              allowOtherPerformances: !temporary);
        } else if (temporary) {
          result = await musicCatalogService.prepareSameRecordingUpload(
              requested,
              expectedServer: failedRoute!.server,
              isCurrent: current);
        } else {
          result = await musicCatalogService.prepareAlternateUpload(requested,
              expectedServer: expectedServer ?? route?.preferredServer,
              isCurrent: current);
        }
      }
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
          !result.sameRecording ||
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
      bool fromWatchDetails = false,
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
        fromWatchDetails: fromWatchDetails,
        queueTraversal: queueTraversal,
        canFindAlternate: canFindAlternate,
        backendRequest: backendRequest,
        reserveInstanceFallback: reserveInstanceFallback,
        onPrepared: onPrepared,
        onBackendRequest: onBackendRequest,
        onRetry: onRetry);
    return audio && !fromWatchDetails
        ? _withMusicStartupBudget(video, resolve, resume: retainOnFailure)
        : resolve();
  }

  Future<Video?> _resolveSelectedPlaybackVideo(Video video,
      {required bool audio,
      required bool Function() active,
      bool retainOnFailure = false,
      bool stagedChoice = false,
      bool fromWatchDetails = false,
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
    Future<MusicAlternateUploadResult?>? preferred;
    var selecting = true;
    bool selectingSong() =>
        selecting && active() && (canFindAlternate?.call() ?? true);
    final dynamicSong = audio &&
        !fromWatchDetails &&
        !retainOnFailure &&
        backendRequest == null &&
        video.musicMetadata != null &&
        tap?.retry != true;
    try {
      var resolved = await _resolveOriginalPlaybackVideo(video,
          fromWatchDetails: fromWatchDetails,
          audio: audio,
          active: active,
          retainOnFailure: retainOnFailure,
          backendRequest: backendRequest,
          reserveInstanceFallback: reserveInstanceFallback,
          onPrepared: onPrepared,
          onRetry: onRetry, onBackendRequest: (request) {
        attempt = request;
        // This callback follows the local file, cached opening and prepared
        // handoff checks. Never search the catalogue for those fast paths.
        if (dynamicSong && video.canRoutePublicly) {
          preferred ??= _findSavedSong(video, request, selectingSong);
        }
        if (tap?.current == true && active()) {
          tap!.trackNadekoAttempt(
              video, request.server, RecordingFailureStage.metadata);
        }
        onBackendRequest?.call(request);
      });
      if (dynamicSong &&
          resolved != null &&
          attempt != null &&
          resolved.canRoutePublicly &&
          !video.canRoutePublicly) {
        // A thin import may have no visibility or artist information until
        // its selected instance supplies the original recording details.
        preferred = _findSavedSong(resolved, attempt!, selectingSong);
      }
      if (preferred != null && resolved != null && selectingSong()) {
        resolved = await _useSavedSongMatch(
            video, resolved, preferred!, selectingSong);
        if (!active()) return null;
      }
      if (resolved != null && tap?.current == true && active()) {
        final route = resolved.playbackConnection ?? resolved.backendPlayback;
        tap!.trackNadekoAttempt(
            resolved, route?.server, RecordingFailureStage.audio);
      }
      return resolved;
    } catch (error) {
      if (error is PlaybackNetworkOffline ||
          error is PlaybackNetworkRecoveryInProgress) {
        rethrow;
      }
      if (!audio ||
          fromWatchDetails ||
          video.musicMetadata == null ||
          backendRequest != null) {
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
      MusicAlternateUploadCursor? recoveryPage;
      if (dynamicSong && attempt != null && isUnavailableMusicVideo(error)) {
        preferred ??=
            _findSavedSong(video, attempt!, selectingSong, unavailable: true);
        if (preferred != null) {
          final match = await preferred;
          if (!maySearch() || !attempt!.isAdmitted(db)) return null;
          if (match != null &&
              match.status != MusicAlternateUploadStatus.ready &&
              match.status != MusicAlternateUploadStatus.exhausted) {
            throw match;
          }
          recoveryPage = match?.remainingCandidates;
          final alternate =
              await _useSavedSongMatch(video, null, preferred!, selectingSong);
          if (!maySearch()) return null;
          if (alternate != null) return alternate;
        }
      }
      final Video? alternate;
      try {
        alternate = await _alternateAfterFailure(video, error,
            active: maySearch,
            stagedChoice: stagedChoice,
            recoveryPage: recoveryPage,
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
    } finally {
      selecting = false;
    }
  }
}
