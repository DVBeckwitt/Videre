part of 'player.dart';

extension _RollingMusic on _AdjacentMusicPreparation {
  bool get _canPrepare =>
      _active &&
      _playbackReady &&
      !MusicStartupPriority.active.value &&
      !player._sessionTransitionPending &&
      !player._preparingSelectedSong &&
      player._inMusicQueue &&
      player.settings.state.musicQueuePrefetchCount > 0;

  bool _mayWarm(MusicPreparationToken token) =>
      token.isCurrent &&
      _canPrepare &&
      player.musicPrefetchNetworkPolicy.value == MusicPrefetchAdmission.allowed;

  MusicPreparationStatus get _waiting =>
      player.musicPrefetchNetworkPolicy.value ==
              MusicPrefetchAdmission.waitingForWifi
          ? MusicPreparationStatus.waitingForWifi
          : MusicPreparationStatus.deferred;

  void _policyChanged() {
    reset();
    schedule();
  }

  void suspendRolling([IdedVideo? selecting]) {
    rolling.reset();
    if (player.awaitMusicStandby == null) return;
    for (final song in _songs.values) {
      final source = song.source;
      if (song.stage &&
          source is Video &&
          !source.downloadPlaybackOnly &&
          playbackQueueId(song.entry) != player.state.currentQueueId &&
          source.explicitMusicDownload == null &&
          CachedMusicPlayback.of(source) == null &&
          (selecting == null ||
              playbackQueueId(selecting) != playbackQueueId(song.entry))) {
        song.stage = false;
      }
    }
    _publish();
  }

  void setPlaybackReady(bool ready) {
    if (_playbackReady == ready) return;
    _playbackReady = ready;
    if (!ready) suspendRolling();
    schedule();
  }

  void _scheduleRolling(List<IdedVideo> neighbors) {
    if (!_canPrepare) {
      rolling.reset();
      if (player.settings.state.musicQueuePrefetchCount == 0) {
        _songs.clear();
        _publish();
      }
      return;
    }
    final count = player.settings.state.musicQueuePrefetchCount;
    final state = player.state;
    final upcoming = <IdedVideo>[];
    final seen = {state.currentQueueId};
    Iterable<String> order = state.playQueue;
    if (player.playlistComplete &&
        player._queueRepeatMode == PlayerRepeat.repeatAll) {
      order = order.followedBy(
          (state.videos.isNotEmpty ? state.videos : state.offlineVideos)
              .map(playbackQueueId));
    }
    for (final id in order) {
      if (!seen.add(id) ||
          player._skipUnavailableId(id, true) ||
          !player._canOpenQueueId(id)) continue;
      final target = player._queueEntry(id);
      if (!player._isMusicEntry(target)) break;
      upcoming.add(target!);
      if (upcoming.length == count) break;
    }
    _songs.removeWhere((_, song) =>
        !upcoming.contains(song.entry) && !neighbors.contains(song.entry));
    final previous = player.adjacentMusicEntry(previous: true);
    _publish();
    unawaited(rolling.setWindow(upcoming,
        previous: neighbors.contains(previous) && !upcoming.contains(previous)
            ? previous
            : null));
  }

  _AdjacentSong _song(IdedVideo entry) {
    final id = playbackQueueId(entry);
    final existing = _songs[id];
    if (existing != null && existing.entry == entry) return existing;
    return _songs[id] = _AdjacentSong(entry);
  }

  void _admitCached(
      _AdjacentSong song, Video entry, Server server, CachedMusicPlayback pin) {
    final source = song.source;
    final cached = source is Video ? CachedMusicPlayback.of(source) : null;
    final account = WatchVideoAccount.fromServer(server);
    if (cached?.owner != pin.owner ||
        cached?.rendition != pin.rendition ||
        cached?.currentRangesOnly != pin.currentRangesOnly ||
        cached?.account != account) {
      // The cache account controls byte access. Keep the catalog origin for
      // saved songs and any later uncached playback.
      song.source = entry.copyWith(
          playbackSourceId: CachedMusicPlayback(pin.owner, pin.rendition,
              account: account, currentRangesOnly: pin.currentRangesOnly));
    }
    song.stage = true;
    _publish();
  }

  String? _exactMusicRendition(ProgressiveAudioSource source) {
    final resources = source.playbackCache?['resources'];
    final descriptor = resources is List ? resources.firstOrNull : null;
    final key = descriptor is Map &&
            descriptor['persistent'] == true &&
            descriptor['url'] == source.sourceUrl
        ? descriptor['key']
        : null;
    return key is String ? sha256.convert(utf8.encode(key)).toString() : null;
  }

  bool _adjacent(IdedVideo entry) => _neighbors.contains(entry);

  Future<String?> _downloadProof(_AdjacentSong song, DownloadedVideo saved,
      MusicPreparationToken token) async {
    final reference = musicDownloadFingerprint(saved);
    final verified = song.verifiedDownload;
    final storage = DownloadStorage();
    if (verified != null && verified.$1 == reference) {
      final live = await storage.audioFileProof(saved);
      if (!token.isCurrent) return null;
      if (live == verified.$2) return live;
    }
    final proof = await storage.audioFileProof(saved, verifyCompletion: true);
    if (!token.isCurrent) return null;
    song.verifiedDownload = proof == null ? null : (reference, proof);
    return proof;
  }

  Future<void> _preparePrevious(
      IdedVideo entry, MusicPreparationToken token) async {
    final status = await _probeOpening(entry, token);
    if (!token.isCurrent) return;
    if (status == null) {
      await _warmOpening(entry, token);
    } else if (status == MusicPreparationStatus.buffered ||
        status == MusicPreparationStatus.offline) {
      await _prepareCached(entry, status, token);
    }
  }

  Future<void> _prepareCached(IdedVideo entry, MusicPreparationStatus status,
      MusicPreparationToken token) async {
    if (!_adjacent(entry) || !_mayWarm(token) || !token.isCurrent) return;
    final source = _song(entry).source;
    if (source == null || player.isMusicStandbyBuffered?.call(source) == true)
      return;
    await _stageOpening(_song(entry), source, token);
  }

  Future<bool> _stageOpening(
      _AdjacentSong song, IdedVideo source, MusicPreparationToken token) async {
    if (!player.admitsMusicStandby(song.entry)) return false;
    song.stage = true;
    _publish();
    token.onCancel(() {
      if (identical(_songs[playbackQueueId(song.entry)], song) &&
          !player._sessionTransitionPending &&
          !player._preparingSelectedSong &&
          player.state.currentQueueId != playbackQueueId(song.entry)) {
        song.stage = false;
        _publish();
      }
    });
    return await player.awaitMusicStandby?.call(source) ?? false;
  }

  Future<AudioPlaybackSources?> _openingPlan(
          IdedVideo source, MusicPreparationToken token,
          {bool selectedOriginOnly = true}) =>
      resolveAudioPlaybackSources(
        video: source is Video ? source : null,
        offlineVideo: source is DownloadedVideo ? source : null,
        selectedOriginOnly: selectedOriginOnly,
        skipDownload: source is Video && !source.downloadPlaybackOnly,
        sessionId: 'music-opening:${playbackQueueId(source)}',
        isCurrent: () => token.isCurrent && _canPrepare,
        openedAudioTrack: player.openedAudioTrack,
      );

  Future<MusicPreparationStatus?> _probeOpening(
      IdedVideo entry, MusicPreparationToken token) async {
    if (!token.isCurrent || !_canPrepare)
      return MusicPreparationStatus.deferred;
    final song = _song(entry);
    final database = db;
    if (isLocalMusicPlaybackId(entry.videoId)) {
      final track = player._authorizedLocalTrack(entry.videoId);
      if (track == null) return MusicPreparationStatus.failed;
      // A document provider may need its own network connection to serve a URI.
      if (track.isDocumentProvider) return MusicPreparationStatus.deferred;
      final format =
          await LocalMusicLibrary.instance.readTrackAudioFormat(track);
      if (!token.isCurrent ||
          player._authorizedLocalTrack(entry.videoId)?.uri != track.uri) {
        return MusicPreparationStatus.failed;
      }
      if (format == null) return MusicPreparationStatus.failed;
      song.source = entry;
      song.stage = true;
      _publish();
      return MusicPreparationStatus.offline;
    }

    final pinned = explicitAudioDownloadFingerprint(entry);
    if (entry is DownloadedVideo || pinned != null) {
      final saved = pinned != null
          ? readyMusicDownload(database, entry.videoId, fingerprint: pinned)
          : entry as DownloadedVideo;
      if (saved == null || saved.profileId != database.profileId) {
        return MusicPreparationStatus.failed;
      }
      final proof = await _downloadProof(song, saved, token);
      if (!token.isCurrent || !_canPrepare || !identical(database, db)) {
        return MusicPreparationStatus.deferred;
      }
      final expected =
          pinned == null ? null : pinnedMusicDownloadFileProof(pinned);
      if (proof == null || expected != null && proof != expected) {
        return MusicPreparationStatus.failed;
      }
      song.source = entry;
      song.stage = true;
      _publish();
      return MusicPreparationStatus.offline;
    }
    if (entry is! Video) return MusicPreparationStatus.failed;
    // An unverified playlist row can adopt another route on selection.
    if (entry.watchSource?.isProvisionalPlaylistOrigin == true) {
      return MusicPreparationStatus.deferred;
    }
    final activity = await _activityFor(entry, database);
    if (activity == null) return MusicPreparationStatus.deferred;
    final selected = activity.primary;
    bool current() =>
        token.isCurrent &&
        _canPrepare &&
        player.admitsMusicStandby(entry) &&
        identical(db, database) &&
        activity.isCurrentPrimary();

    if (!current()) return MusicPreparationStatus.deferred;
    final explicit = CachedMusicPlayback.of(entry);
    final saved = explicit != null
        ? null
        : await _downloadedOpening(entry, database, activity, current);
    if (!current()) return MusicPreparationStatus.deferred;
    final stored = admittedMusicDownload(saved);
    if (isAutomaticMusicFile(saved) ||
        stored != null && await _downloadProof(song, stored, token) != null) {
      if (!current()) return MusicPreparationStatus.deferred;
      song.source = saved;
      song.stage = true;
      _publish();
      return MusicPreparationStatus.offline;
    }
    if (!current()) return MusicPreparationStatus.deferred;
    if (entry.downloadPlaybackOnly) return MusicPreparationStatus.failed;
    final prepared =
        _admitsPreparedSource(entry, song.source) ? song.source : null;
    final standby =
        player.isMusicStandbyBuffered?.call(prepared ?? entry) == true;
    final owner = musicCacheOwnerDescriptor(selected);
    if (owner == null) return MusicPreparationStatus.deferred;
    final ownerId = cachedMusicOwner(selected);
    if (explicit != null) {
      if (explicit.owner != ownerId ||
          explicit.source(selected, entry.videoId) == null) {
        return MusicPreparationStatus.failed;
      }
      final exact = await PlaybackCache.musicOpening(owner, entry.videoId,
          rendition: explicit.rendition,
          currentRangesOnly: explicit.currentRangesOnly);
      if (!current()) return MusicPreparationStatus.deferred;
      if (exact != MusicOpeningState.complete)
        return MusicPreparationStatus.failed;
      _admitCached(song, entry, selected, explicit);
      return MusicPreparationStatus.offline;
    }
    final known = prepared is Video && CachedMusicPlayback.of(prepared) == null
        ? prepared
        : entry;
    if (known.adaptiveFormats != null &&
        (known.playbackConnection ?? known.backendPlayback)
                ?.matches(selected) ==
            true) {
      final first = (await _openingPlan(known, token))?.sources.firstOrNull;
      if (!current()) return MusicPreparationStatus.deferred;
      if (first is ProgressiveAudioSource && first.playbackCache != null) {
        final exact = await PlaybackCache.warmMusicOpening(
            uri: first.sourceUrl,
            playbackCache: first.playbackCache!,
            headers: first.headers,
            requestId: PlaybackCache.nextMusicOpeningRequestId(),
            cacheOnly: true);
        if (!current()) return MusicPreparationStatus.deferred;
        final result = _openingStatus(exact);
        if (result != null) {
          song.source = known;
          song.preparedOpening = first.sourceUrl;
          if (known.playbackSourceId is MusicAlternateUpload) {
            return MusicPreparationStatus.buffered;
          }
          if (exact == MusicOpeningState.complete) {
            final rendition = _exactMusicRendition(first);
            if (rendition != null && ownerId != null) {
              _admitCached(
                  song,
                  entry,
                  selected,
                  CachedMusicPlayback(ownerId, rendition,
                      currentRangesOnly: true));
            }
          }
          return result;
        }
        if (exact == MusicOpeningState.unavailable && !_adjacent(entry)) {
          return standby ? MusicPreparationStatus.buffered : _waiting;
        }
      }
      return standby ? MusicPreparationStatus.buffered : null;
    }
    final state = await PlaybackCache.musicOpening(owner, entry.videoId);
    if (!current()) return MusicPreparationStatus.deferred;
    if (state == MusicOpeningState.complete) {
      final complete =
          (await listCachedMusicSongs(selected, currentRangesOnly: true))
              .where((s) => s.videoId == entry.videoId)
              .firstOrNull;
      if (!current()) return MusicPreparationStatus.deferred;
      if (complete != null && ownerId != null) {
        _admitCached(
            song,
            entry,
            selected,
            CachedMusicPlayback(ownerId, complete.rendition,
                currentRangesOnly: true));
        return MusicPreparationStatus.offline;
      }
    }
    if (state == MusicOpeningState.buffered || standby)
      return MusicPreparationStatus.buffered;
    return state == MusicOpeningState.unavailable && !_adjacent(entry)
        ? _waiting
        : null;
  }

  MusicPreparationStatus? _openingStatus(MusicOpeningState result) =>
      switch (result) {
        MusicOpeningState.complete => MusicPreparationStatus.offline,
        MusicOpeningState.buffered => MusicPreparationStatus.buffered,
        _ => null,
      };

  Future<MusicPreparationStatus> _warmOpening(
          IdedVideo entry, MusicPreparationToken token) =>
      MusicStartupBudget.speculate(() => MusicPlaybackTrace.withRole(
          MusicRequestRole.prefetch, () => _warmAdjacentOpening(entry, token)));

  Future<MusicPreparationStatus> _warmAdjacentOpening(
      IdedVideo entry, MusicPreparationToken token) async {
    if (!_mayWarm(token)) return _waiting;
    final song = _song(entry);
    final database = db;
    if (entry is! Video) return MusicPreparationStatus.deferred;
    final activity = await _activityFor(entry, database);
    if (activity == null ||
        !activity.isCurrentPrimary() ||
        !player.admitsMusicStandby(entry) ||
        !_mayWarm(token) ||
        !identical(database, db)) return _waiting;
    final selected = activity.primary;
    if (MusicAvailabilityHistory.forConnection(database, selected)
        .recentlyMissing(entry.videoId)) {
      return MusicPreparationStatus.deferred;
    }
    try {
      song.speculativeMetadata = true;
      Video? opening;
      try {
        final resolved =
            await (song.preparation = _prepare(song, token: token));
        if (!_mayWarm(token) || !player.admitsMusicStandby(entry)) {
          return _waiting;
        }
        if (resolved is! Video || resolved.downloadPlaybackOnly)
          return MusicPreparationStatus.failed;
        var selectedSong = resolved;
        final route = resolved.playbackConnection ?? resolved.backendPlayback;
        if (route != null &&
            resolved.canRoutePublicly &&
            resolved.playbackSourceId is! MusicAlternateUpload &&
            song.preparedOpening == null &&
            _findAlternates) {
          bool current() =>
              _mayWarm(token) &&
              _findAlternates &&
              player.admitsMusicStandby(entry) &&
              identical(database, db) &&
              identical(_songs[playbackQueueId(entry)], song) &&
              activity.isCurrentPrimary();
          final lookup = player._findSavedSong(resolved, route, current);
          if (lookup != null) {
            final match = await lookup;
            if (!current()) return _waiting;
            if (match?.status == MusicAlternateUploadStatus.rateLimited) {
              final error = match?.failure;
              throw MusicPreparationCooldown(
                  error is InvidiousServiceError && error.retryAfter != null
                      ? error.retryAfter!
                      : const Duration(seconds: 30));
            }
            selectedSong = await player._useSavedSongMatch(
                    entry, resolved, lookup, current) ??
                resolved;
            if (!current()) return _waiting;
            song.source = selectedSong;
          }
        }
        opening = selectedSong;
        return await _warmSource(song, selectedSong, token, activity);
      } catch (error) {
        final missing = classifyMusicAlternateFailure(error) ==
            MusicAlternateUploadStatus.exhausted;
        final source = opening ?? song.source;
        if (!missing ||
            source is Video &&
                source.playbackSourceId is MusicAlternateUpload) {
          rethrow;
        }
        if (entry.musicMetadata?.versionOrigin != null) {
          // A deliberate selection can recheck its own original identity. A
          // speculative search must not substitute a pinned or repaired row.
          return MusicPreparationStatus.deferred;
        }
        if (!_findAlternates) return MusicPreparationStatus.failed;
        bool current() =>
            _findAlternates &&
            _mayWarm(token) &&
            player.admitsMusicStandby(entry) &&
            identical(db, database) &&
            activity.isCurrentPrimary() &&
            identical(_songs[playbackQueueId(entry)], song);
        if (!current()) return _waiting;
        final match = await musicCatalogService.prepareAlternateUpload(entry,
            expectedServer: selected, isCurrent: current);
        if (!current()) return _waiting;
        if (match.status == MusicAlternateUploadStatus.rateLimited) {
          final failure = match.failure;
          if (failure is NerdVpnAccessRequired) throw failure;
          throw MusicPreparationCooldown(failure is InvidiousServiceError
              ? failure.retryAfter ?? const Duration(seconds: 30)
              : const Duration(seconds: 30));
        }
        final upload = match.automatic;
        if (match.status != MusicAlternateUploadStatus.ready ||
            upload == null) {
          return MusicPreparationStatus.failed;
        }
        final replacement = MusicAlternateUpload(upload,
                confident: true,
                sameRecording: match.sameRecording,
                remainingCandidates: match.remainingCandidates)
            .playbackFor(entry);
        song.preparedOpening = null;
        song.source = replacement;
        return await _warmSource(song, replacement, token, activity);
      }
    } on NerdVpnAccessRequired catch (error) {
      if (error.state != 'rateLimited') rethrow;
      var retryAt = error.retryAt;
      if (retryAt == null && NerdVpnAccess.supports(selected)) {
        // The native transport can return just the state. The selected
        // account's local access record retains its retry deadline.
        try {
          retryAt = (await NerdVpnAccess.instance.status(selected)).retryAt;
        } on NerdVpnAccessRequired {
          // A missing deadline still defers the whole speculative window.
        }
      }
      throw MusicPreparationCooldown(
          retryAt?.difference(DateTime.now()) ?? const Duration(seconds: 30));
    } on InvidiousServiceError catch (error) {
      if (error.retryAfter != null ||
          error.retryAfterIsInvalid ||
          error.statusCode == 429) {
        throw MusicPreparationCooldown(
            error.retryAfter ?? const Duration(seconds: 30));
      }
      rethrow;
    } on PlatformException catch (error) {
      if (error.code == 'MUSIC_PREFETCH_RETRY') {
        final millis = error.details;
        throw MusicPreparationCooldown(millis is int
            ? Duration(milliseconds: millis)
            : const Duration(seconds: 30));
      }
      rethrow;
    } finally {
      song.preparation = null;
      song.speculativeMetadata = false;
    }
  }

  Future<MusicPreparationStatus> _warmSource(_AdjacentSong song, Video resolved,
      MusicPreparationToken token, ActivityInstanceRoute activity) async {
    bool current() => _mayWarm(token) && player.admitsMusicStandby(song.entry);
    MusicPreparationStatus failedOpening(
        [MusicPreparationStatus status =
            MusicPreparationStatus.openingFailed]) {
      if (token.isCurrent) {
        // A failed stream URL can expire independently of its queue entry.
        // The next deliberate attempt must resolve it again.
        service.discardPreparedMusic(resolved);
        song.refreshOpening = true;
        song.source = null;
        song.preparedOpening = null;
        song.stage = false;
        _publish();
      }
      return status;
    }

    const missing = NoPlayableMusicRendition();
    final isAlternate = resolved.playbackSourceId is MusicAlternateUpload;
    bool canRecoverOriginal() =>
        canTryBackendForMissingRendition(resolved, missing) ||
        canTryBackupForMissingRendition(resolved, missing);

    final plan = await _openingPlan(resolved, token);
    final first = plan?.sources.firstOrNull;
    final route = resolved.playbackConnection ?? resolved.backendPlayback;
    if (!current()) return _waiting;
    if (route == null || !audioPlaybackRouteIsCurrent(route)) {
      return failedOpening();
    }
    if (first is! ProgressiveAudioSource ||
        validatedMediaUrl(first.sourceUrl, route.server) == null) {
      if (!isAlternate) {
        if (canRecoverOriginal() ||
            first == null && resolved.hasIncompletePlaybackMetadata) {
          return failedOpening(MusicPreparationStatus.deferred);
        }
        // The speculative reader cannot use companion-only or
        // non-progressive playback sources.
        final foreground =
            await _openingPlan(resolved, token, selectedOriginOnly: false);
        if (!current() || !audioPlaybackRouteIsCurrent(route)) {
          return _waiting;
        }
        if (foreground?.sources.isNotEmpty == true) {
          return failedOpening(MusicPreparationStatus.deferred);
        }
      }
      return failedOpening();
    }
    final MusicOpeningState result;
    try {
      if (_adjacent(song.entry) && first.mediaCompanions == null) {
        // The mounted adjacent decoder buffers this song directly. Native
        // playback enforces the source origin on every redirect.
        final ready = await _stageOpening(song, resolved, token);
        if (!current()) return _waiting;
        if (!ready) return failedOpening();
        song.preparedOpening = first.sourceUrl;
        final entry = song.entry;
        final owner = cachedMusicOwner(activity.primary);
        final rendition = _exactMusicRendition(first);
        final cache = first.playbackCache;
        if (!isAlternate &&
            entry is Video &&
            entry.videoId == resolved.videoId &&
            owner != null &&
            rendition != null &&
            cache?['musicSong'] is Map &&
            route.matches(activity.primary) &&
            activity.isCurrentPrimary()) {
          // Standby may have read this entire short file while opening.
          // Check its exact persistent rendition without another media request.
          final proof = await PlaybackCache.warmMusicOpening(
                  uri: first.sourceUrl,
                  playbackCache: cache!,
                  headers: first.headers,
                  requestId: PlaybackCache.nextMusicOpeningRequestId(),
                  cacheOnly: true)
              .timeout(const Duration(milliseconds: 350),
                  onTimeout: () => MusicOpeningState.unavailable)
              .catchError((Object _) => MusicOpeningState.unavailable);
          if (!current()) return _waiting;
          if (proof == MusicOpeningState.complete &&
              identical(_songs[playbackQueueId(entry)], song) &&
              audioPlaybackRouteIsCurrent(route) &&
              activity.isCurrentPrimary()) {
            _admitCached(song, entry, activity.primary,
                CachedMusicPlayback(owner, rendition, currentRangesOnly: true));
            return MusicPreparationStatus.offline;
          }
        }
        return MusicPreparationStatus.buffered;
      }
      final identity = first.playbackCache;
      if (identity == null) return MusicPreparationStatus.deferred;
      final id = PlaybackCache.nextMusicOpeningRequestId();
      token.onCancel(() => unawaited(PlaybackCache.cancelMusicOpening(id)));
      result = await PlaybackCache.warmMusicOpening(
          uri: first.sourceUrl,
          playbackCache: identity,
          headers: first.headers,
          requestId: id);
    } catch (error) {
      if (current() &&
          audioPlaybackRouteIsCurrent(route) &&
          first.uri.origin == Uri.parse(route.server.url).origin) {
        final delay = switch (error) {
          MusicPreparationCooldown(:final duration) => duration,
          PlatformException(
            code: 'MUSIC_PREFETCH_RETRY',
            details: final int ms
          ) =>
            Duration(milliseconds: ms),
          _ => null,
        };
        if (delay != null) {
          service.rememberMusicMediaCooldown(route.server, delay);
        }
      }
      final prefetchCode = error is PlatformException ? error.code : null;
      if (prefetchCode == 'MUSIC_PREFETCH_FAILED') return failedOpening();
      if (prefetchCode != 'MUSIC_PREFETCH_UPLOAD_UNAVAILABLE' &&
          classifyMusicAlternateFailure(error) !=
              MusicAlternateUploadStatus.exhausted) {
        failedOpening();
        rethrow;
      }
      failedOpening();
      if (isAlternate) {
        return MusicPreparationStatus.openingFailed;
      }
      // An untested original source is still eligible for automatic playback.
      if (plan!.sources.length > 1 || canRecoverOriginal()) {
        return MusicPreparationStatus.deferred;
      }
      if (!current()) return _waiting;
      // The foreground can also use granted media companion hosts. Check
      // their admitted URLs while keeping speculation to one net read.
      final foreground =
          await _openingPlan(resolved, token, selectedOriginOnly: false);
      if (!current() || !audioPlaybackRouteIsCurrent(route)) {
        return _waiting;
      }
      final onlySource = foreground?.sources.singleOrNull;
      if (onlySource is! ProgressiveAudioSource ||
          onlySource.uri != first.uri) {
        return MusicPreparationStatus.deferred;
      }
      throw missing;
    }
    if (!current()) return _waiting;
    if (_openingStatus(result) != null) {
      song.preparedOpening = first.sourceUrl;
      if (isAlternate) {
        return MusicPreparationStatus.buffered;
      }
    }
    return _openingStatus(result) ??
        (result == MusicOpeningState.unavailable
            ? MusicPreparationStatus.deferred
            : failedOpening());
  }
}
