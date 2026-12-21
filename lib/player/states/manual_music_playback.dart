part of 'audio_player.dart';

/// A manual selection owns this silent decoder until its queue command arrives.
/// It is independent of the old song's automatic next/previous window.
class _ManualMusicDecoder {
  final AudioPlayerCubit owner;
  final _StandbyAudio slot;
  final Duration startAt;
  final bool Function() isCurrent;
  final LocalMusicTrack? Function(String) openedAudioTrack;
  final bool borrowedAdjacent;
  final bool skipDownload;
  final _database = db;
  final _profile = db.profileId;
  final _proxy = NetworkProxy.instance.config;
  final cancelled = Completer<bool>();
  AudioPlaybackSources? admittedPlan;
  bool? providerCanSeek;
  ManualMusicSourceFailure? exhaustedSourceFailure;
  ManualMusicSourceFailure? terminalSourceFailure;
  int sourceIndex = 0;
  Duration? audibleCutoff;
  bool changedDecoder = false;

  _ManualMusicDecoder(this.owner, this.slot, this.startAt, this.isCurrent,
      this.openedAudioTrack,
      {required this.borrowedAdjacent, required this.skipDownload});

  bool get decoderReady =>
      !slot.decoder.playing &&
      slot.decoder.processingState == ProcessingState.ready &&
      slot.decoder.playbackEvent.errorCode == null;

  bool get sameOwnerContext =>
      identical(db, _database) &&
      db.profileId == _profile &&
      !NetworkProxy.instance.isChanging &&
      identical(_proxy, NetworkProxy.instance.config);

  bool get samePlaybackContext =>
      sameOwnerContext &&
      slot.matches(slot.entry) &&
      _routeIsCurrent(admittedPlan?.playbackRoute);

  bool get inScope => isCurrent() && samePlaybackContext;

  // Check startup candidates at audible handoffs without a database lookup on
  // each mixer tick for primary playback.
  bool get startupRouteIsCurrent =>
      _routeIsCurrent(admittedPlan?.playbackRoute, includeStartupSource: true);

  bool _routeIsCurrent(BackendPlayback? route,
      {bool includeStartupSource = false}) {
    final entry = slot.entry;
    final source = entry is Video ? entry.playbackSourceId : null;
    return route == null ||
        (!route.isInstanceFallback &&
            route.activityRoute == null &&
            source is! MusicAlternateUpload &&
            !(includeStartupSource &&
                (source is ReusedMusicAudio ||
                    source is PreparedMusicSource))) ||
        audioPlaybackRouteIsCurrent(route);
  }

  Future<bool> prepare() async {
    final entry = slot.entry;
    final offline = entry is DownloadedVideo ? entry : null;
    if (offline != null && offline.profileId != _profile) return false;
    final decoder = slot.decoder;
    bool active() => !cancelled.isCompleted && inScope;
    var blockedMediaOrigin = false;
    final session = 'selection:${identityHashCode(this)}:'
        '${DateTime.now().microsecondsSinceEpoch}';
    Future<AudioPlaybackSources?> resolve({bool verifyCompletion = true}) =>
        resolveAudioPlaybackSources(
            video: entry is Video ? entry : null,
            offlineVideo: offline,
            openedAudioTrack: openedAudioTrack,
            sessionId: session,
            isCurrent: active,
            adoptCompanionOpening: startAt == Duration.zero,
            skipDownload: skipDownload,
            preparedOpening: startAt == Duration.zero && entry is Video
                ? owner.player.preparedMusicOpening(entry)
                : null,
            pausedBrowseOffer: slot.browse?.offer,
            onBlockedMediaOrigin: () => blockedMediaOrigin = true,
            verifyPinnedCompletion: verifyCompletion);
    try {
      final adjacent = borrowedAdjacent
          ? await slot.awaitSelection(
              MusicStartupBudget.current, MusicPlaybackTrace.current, active)
          : await slot.ready;
      if (!active()) return false;
      final plan = await resolve();
      if (!active()) return false;
      if (plan == null) {
        MusicPlaybackTrace.event(MusicPlaybackStage.admission,
            candidate: musicCandidateOrdinal(entry),
            failure: blockedMediaOrigin
                ? MusicPlaybackFault.blockedOrigin
                : MusicPlaybackFault.noRendition);
        if (entry is Video && offline == null) {
          terminalSourceFailure = blockedMediaOrigin
              ? const ManualMusicSourceFailure(_NoAdmittedAudioOrigin(),
                  reason: PlaybackFailureReason.separateMediaHost)
              : ManualMusicSourceFailure(StateError('No audio rendition'));
        }
        return false;
      }
      final route = plan.playbackRoute;
      final remoteSource =
          route == null ? null : (route: route, quality: plan.streamingQuality);
      bool admitted() => active() && _routeIsCurrent(route);
      if (!admitted()) return false;
      if (plan.sources.isEmpty &&
          entry is Video &&
          entry.musicMetadata != null &&
          !owner._requiresLocalSource(entry) &&
          !entry.downloadPlaybackOnly) {
        if (blockedMediaOrigin) {
          MusicPlaybackTrace.event(MusicPlaybackStage.admission,
              candidate: musicCandidateOrdinal(entry),
              failure: MusicPlaybackFault.blockedOrigin);
          terminalSourceFailure = const ManualMusicSourceFailure(
              _NoAdmittedAudioOrigin(),
              reason: PlaybackFailureReason.separateMediaHost);
        } else {
          MusicPlaybackTrace.event(MusicPlaybackStage.streams,
              candidate: musicCandidateOrdinal(entry),
              failure: MusicPlaybackFault.noRendition);
          exhaustedSourceFailure = ManualMusicSourceFailure(
              const NoPlayableMusicRendition(),
              failedRemoteSource: remoteSource);
        }
        return false;
      }
      final provider = providerMusicTrackForPlayback(entry.videoId);
      if (provider != null) {
        providerCanSeek =
            await LocalMusicLibrary.instance.canSeekProviderTrack(provider);
        if (!active()) return false;
      }
      final position = providerCanSeek == false ? null : startAt;
      final browse = slot.browse;
      final browseReady = browse == null ||
          (entry is Video &&
              position == Duration.zero &&
              await browse.promote(entry, plan, admitted));
      if (!browseReady) {
        if (entry is! Video) {
          browse.recordFailure(PausedMusicHandoffFailure.responseChanged);
        } else if (position != Duration.zero) {
          browse.recordFailure(PausedMusicHandoffFailure.requestedSeek);
        }
        await browse.revoke();
      }
      if (!admitted()) return false;
      BackendPlayback? blockedRoute;
      PlayerException? otherRenditionFailure;
      for (var index = 0; index < plan.sources.length; index++) {
        if (blockedRoute != null &&
            !audioPlaybackRouteIsCurrent(blockedRoute)) {
          return false;
        }
        var openingSource = false;
        try {
          await owner._setMusicGain(decoder, plan.sources[index]);
          if (!admitted()) return false;
          if (index != 0 ||
              !browseReady ||
              !decoderReady ||
              !samePreparedAudioSource(adjacent, plan)) {
            // Android completes this call after ExoPlayer reports STATE_READY.
            changedDecoder = true;
            openingSource = true;
            slot.checkOpening(plan.sources, index);
            final source = plan.sources[index];
            if (index == 0 &&
                position == Duration.zero &&
                entry is Video &&
                source is ProgressiveAudioSource) {
              final writer =
                  BrowseMusicOpening.instance.joinSelected(entry, source);
              if (writer != null) {
                await writer;
                if (!admitted()) return false;
              }
            }
            await owner._openAudioSource(decoder, source,
                entry: entry,
                position: position,
                isCurrent: admitted,
                route: plan.playbackRoute,
                nextOpening:
                    _nextOpening(plan.sources, index, plan.audioOnlySources),
                budget: MusicStartupBudget.current);
            openingSource = false;
          }
          if (!admitted()) return false;
          if (position != null && decoder.position != position) {
            changedDecoder = true;
            await decoder.seek(position);
          }
        } on PlayerException catch (error) {
          if (openingSource &&
              entry is Video &&
              _remoteAudioSource(plan.sources[index]) &&
              _networkAudioFailure(error)) {
            final player = owner.player;
            final occurrence = player.networkPlaybackOccurrence;
            final recovery = await player.playbackNetworkHandoff.recover(
                occurrence: occurrence,
                transportFailure: true,
                isCurrent: admitted);
            if (!admitted() ||
                recovery == PlaybackNetworkRecovery.stale ||
                recovery == PlaybackNetworkRecovery.inProgress) {
              return false;
            }
            if (recovery == PlaybackNetworkRecovery.offline) {
              exhaustedSourceFailure = const ManualMusicSourceFailure(
                  PlaybackNetworkOffline(),
                  reason: PlaybackFailureReason.networkOffline);
              return false;
            }
            if (recovery == PlaybackNetworkRecovery.retry) {
              exhaustedSourceFailure =
                  ManualMusicSourceFailure(error, refreshNetworkHandoff: true);
              return false;
            }
          }
          MusicPlaybackTrace.event(MusicPlaybackStage.decoder,
              candidate: musicCandidateOrdinal(entry),
              error: error,
              cache: _musicSourceCache(plan.sources[index], standby: false),
              route: musicPlaybackRoute(plan.playbackRoute));
          if (error.hasInstanceCooldown) {
            terminalSourceFailure = ManualMusicSourceFailure(error,
                reason: PlaybackFailureReason.rateLimited);
            return false;
          }
          final alternate =
              entry is Video && entry.playbackSourceId is MusicAlternateUpload;
          final missingMusicRendition = openingSource &&
              entry is Video &&
              entry.musicMetadata != null &&
              (error.renditionUnplayable ||
                  (error.uploadUnavailable ||
                          isTemporaryMusicMediaFailure(error)) &&
                      _remoteAudioSource(plan.sources[index]));
          if (!admitted()) return false;
          if (error is _StalledOpening) {
            if (error.refresh) {
              exhaustedSourceFailure = ManualMusicSourceFailure(error,
                  refreshStalledOpening: true, canTryInstanceFallback: true);
              return false;
            }
            blockedRoute = plan.playbackRoute;
            otherRenditionFailure = error;
            index = error.next - 1;
            continue;
          }
          if (openingSource &&
              _remoteAudioSource(plan.sources[index]) &&
              _canSwitchAfterMediaRefusal(entry, error)) {
            exhaustedSourceFailure = ManualMusicSourceFailure(error,
                canTryInstanceFallback: true, failedRemoteSource: remoteSource);
            return false;
          }
          if (!missingMusicRendition &&
              !error.backendRetryable &&
              !error.mediaOriginBlocked) {
            final failure = ManualMusicSourceFailure(error,
                failedRemoteSource:
                    openingSource && _remoteAudioSource(plan.sources[index])
                        ? remoteSource
                        : null);
            if (alternate) {
              exhaustedSourceFailure = failure;
            } else if (openingSource &&
                _remoteAudioSource(plan.sources[index])) {
              terminalSourceFailure = failure;
            }
            return false;
          }
          if (!missingMusicRendition &&
              _remoteAudioSource(plan.sources[index])) {
            otherRenditionFailure = error;
          }
          if (index == plan.sources.length - 1) {
            final failure =
                missingMusicRendition ? otherRenditionFailure ?? error : error;
            if (failure.mediaOriginBlocked) {
              final blocked = ManualMusicSourceFailure(failure,
                  reason: PlaybackFailureReason.separateMediaHost);
              if (alternate) {
                exhaustedSourceFailure = blocked;
              } else {
                terminalSourceFailure = blocked;
              }
              return false;
            }
            final canTryInstanceFallback = openingSource &&
                _remoteAudioSource(plan.sources[index]) &&
                _transientAudioOpenFailure(failure);
            exhaustedSourceFailure = ManualMusicSourceFailure(failure,
                canTryInstanceFallback: canTryInstanceFallback,
                failedRemoteSource:
                    openingSource && _remoteAudioSource(plan.sources[index])
                        ? remoteSource
                        : null);
            if (canTryInstanceFallback) {
              plan.playbackRoute
                  ?.recordDecoderOutcome(_database, success: false);
            }
          }
          if (error.mediaOriginBlocked || missingMusicRendition) {
            blockedRoute = plan.playbackRoute;
          }
          continue;
        }
        if (!admitted() || !decoderReady) return false;
        // A grant, saved download, or selected instance may have changed
        // while the native decoder was fetching the first playable samples.
        final confirmed = await resolve(verifyCompletion: false);
        if (confirmed == null ||
            !admitted() ||
            !decoderReady ||
            !samePreparedAudioSource(plan, confirmed, index: index)) {
          return false;
        }
        sourceIndex = index;
        admittedPlan = confirmed;
        MusicPlaybackTrace.event(MusicPlaybackStage.ready,
            candidate: musicCandidateOrdinal(entry),
            cache: _musicSourceCache(confirmed.sources[index],
                standby: borrowedAdjacent && !changedDecoder),
            route: musicPlaybackRoute(confirmed.playbackRoute));
        return true;
      }
    } on MusicStartupBudgetExceeded catch (error) {
      terminalSourceFailure = ManualMusicSourceFailure(error,
          reason: PlaybackFailureReason.temporaryStreamFailure);
    } catch (_) {
      // The parent owns feedback for this selection. The playing song keeps
      // its original recovery, progress and playback state.
    }
    return false;
  }
}
