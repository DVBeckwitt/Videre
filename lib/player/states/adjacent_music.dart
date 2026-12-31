part of 'player.dart';

class _AdjacentSong {
  final IdedVideo entry;
  Future<IdedVideo?>? preparation;
  IdedVideo? source;
  String? preparedOpening;
  bool refreshOpening = false;
  bool stage = false;
  bool speculativeMetadata = false;
  bool readingMetadata = false;
  bool receivedMetadata = false;
  ({
    InvidiousServiceError error,
    Future<bool> Function() current
  })? metadataDenial;
  (String, String)? verifiedDownload;

  _AdjacentSong(this.entry);
}

/// Only the mounted audio decoder requests preparation. A playlist, a saved
/// session, or an ordinary video playing as audio never initiates Music reads.
class _AdjacentMusicPreparation {
  static const _rollingJoinGrace = Duration(milliseconds: 200);
  final PlayerCubit player;
  final _listeners = <ValueChanged<List<IdedVideo>>>{};
  final _songs = <String, _AdjacentSong>{};
  final _metadataRequests = <_AdjacentSong, HttpRequestCancellation>{};
  List<IdedVideo> _published = const [];
  StreamSubscription<dynamic>? _repeatChanges;
  late final rolling = MusicQueuePreparation<IdedVideo>(
      idOf: playbackQueueId,
      probe: _probeOpening,
      warm: _warmOpening,
      preparePrevious: _preparePrevious,
      prepareCached: _prepareCached);
  List<IdedVideo> _neighbors = const [];
  bool _playbackReady = false;
  bool _scheduled = false;
  InstanceActivityPreference? _musicInstancePreference;
  Video? recentlyPlayed;
  ({
    _AdjacentSong song,
    MusicStartupBudget budget,
    Future<IdedVideo?> preparation,
    bool rolling,
  })? _joinedMetadata;

  _AdjacentMusicPreparation(this.player);

  // Only this occurrence's dispatched metadata can move to the foreground.
  // Its rolling token still governs any optional cache or alternate work.
  void promotePendingMetadata(IdedVideo? entry, MusicStartupBudget budget,
      {required bool retry}) {
    final song = entry == null ? null : _songs[playbackQueueId(entry)];
    final preparation = song?.preparation;
    _joinedMetadata = song != null &&
            song.entry == entry &&
            preparation != null &&
            (song.readingMetadata || song.receivedMetadata) &&
            !retry
        ? (
            song: song,
            budget: budget,
            preparation: preparation,
            rolling: song.speculativeMetadata,
          )
        : null;
  }

  void releasePendingMetadata(MusicStartupBudget budget) {
    final joined = _joinedMetadata;
    if (joined == null || !identical(joined.budget, budget)) return;
    _joinedMetadata = null;
    if (joined.rolling) {
      _metadataRequests[joined.song]?.cancel();
    }
  }

  bool _ownsPendingMetadata(_AdjacentSong song) {
    final joined = _joinedMetadata;
    return joined != null &&
        identical(joined.song, song) &&
        MusicStartupPriority.ownsWindow(player, joined.budget);
  }

  void add(ValueChanged<List<IdedVideo>> listener) {
    if (!_listeners.add(listener)) return;
    if (_listeners.length == 1) {
      player.musicPrefetchNetworkPolicy.addListener(_policyChanged);
      MusicStartupPriority.active.addListener(schedule);
      _musicInstancePreference =
          InstanceActivityPreferences.preference(db, InstanceActivity.music);
      InstanceActivityPreferences.revision.addListener(_activityChanged);
      final settings = player.settings;
      (PlayerRepeat, int, MusicStreamingQuality, MusicUnavailableSongAction)
          preferences(SettingsState s) => (
                s.playerRepeatMode,
                s.musicQueuePrefetchCount,
                s.musicStreamingQuality,
                s.musicUnavailableSongAction
              );
      var current = preferences(settings.state);
      _repeatChanges = settings.stream.map(preferences).listen((next) {
        if (next == current) return;
        current = next;
        _policyChanged();
      });
    }
    listener(_published);
    schedule();
  }

  void remove(ValueChanged<List<IdedVideo>> listener) {
    _listeners.remove(listener);
    if (_listeners.isEmpty) {
      player.musicPrefetchNetworkPolicy.removeListener(_policyChanged);
      MusicStartupPriority.active.removeListener(schedule);
      InstanceActivityPreferences.revision.removeListener(_activityChanged);
      unawaited(_repeatChanges?.cancel());
      _repeatChanges = null;
      reset();
    }
  }

  void reset({bool clearCooldown = false, bool preserveJoined = true}) {
    final joined = _joinedMetadata?.song;
    final retained = preserveJoined &&
            !clearCooldown &&
            _active &&
            joined != null &&
            _ownsPendingMetadata(joined)
        ? joined
        : null;
    if (retained == null) _joinedMetadata = null;
    rolling.reset(clearCooldown: clearCooldown);
    _neighbors = const [];
    _songs.removeWhere((_, song) => !identical(song, retained));
    for (final entry in _metadataRequests.entries.toList()) {
      // Two occurrences of the same recording can share a metadata response.
      // Do not interrupt a response still needed by a promoted selection.
      if (entry.key.entry.videoId != retained?.entry.videoId) {
        entry.value.cancel();
      }
    }
    recentlyPlayed = null;
    _publish();
  }

  void dispose() {
    player.musicPrefetchNetworkPolicy.removeListener(_policyChanged);
    MusicStartupPriority.active.removeListener(schedule);
    InstanceActivityPreferences.revision.removeListener(_activityChanged);
    reset();
    rolling.dispose();
    _listeners.clear();
    unawaited(_repeatChanges?.cancel());
  }

  bool get _active =>
      _listeners.isNotEmpty &&
      !player.isClosed &&
      !player._isDisposing &&
      !player._switchingProfile &&
      player._profileDatabase.profileId == db.profileId &&
      !NetworkProxy.instance.isChanging &&
      player.state.isAudio &&
      !player.state.isClosing &&
      !player.state.isHidden;

  bool get _findAlternates =>
      player.settings.state.musicUnavailableSongAction ==
      MusicUnavailableSongAction.findAnotherVersion;

  bool _admitsPreparedSource(IdedVideo entry, IdedVideo? source) =>
      player.admitsMusicStandby(entry) &&
      (source is! Video ||
          source.playbackSourceId is! MusicAlternateUpload ||
          _findAlternates ||
          // An explicitly selected replacement belongs to the entry itself.
          entry is Video &&
              identical(entry.playbackSourceId, source.playbackSourceId));

  void schedule() {
    if (_listeners.isEmpty || _scheduled) return;
    _scheduled = true;
    // Foreground switch commands are delivered through a Bloc stream. Let the
    // decoder take its prepared source before retiring the previous window.
    Timer.run(() {
      _scheduled = false;
      if (!_active) {
        reset();
        return;
      }
      if (player._sessionTransitionPending) return;
      final wanted = [
        for (final previous in [false, true])
          if (player.adjacentMusicEntry(previous: previous, automatic: true)
              case final entry?
              when !player._skipUnavailableId(playbackQueueId(entry), true))
            entry,
      ];
      _neighbors = wanted;
      if (player.awaitMusicStandby != null && PlaybackCache.supported) {
        _scheduleRolling(wanted);
        return;
      }
      _songs.removeWhere((id, song) => !wanted.any((e) => e == song.entry));
      for (final entry in wanted) {
        if (MusicStartupPriority.active.value &&
            !_offlineOnlyMusicOpening(entry)) {
          continue;
        }
        final id = playbackQueueId(entry);
        if (_songs.containsKey(id)) continue;
        final song = _songs[id] = _AdjacentSong(entry);
        song.preparation = Future.microtask(() => _prepare(song));
      }
      _publish();
    });
  }

  void _publish() {
    final ready = [
      for (final song in _songs.values)
        if (song.stage &&
            _neighbors.contains(song.entry) &&
            _admitsPreparedSource(song.entry, song.source) &&
            song.source != null)
          song.source!,
    ];
    if (listEquals(ready, _published)) return;
    _published = List.unmodifiable(ready);
    for (final listener in List.of(_listeners)) {
      listener(_published);
    }
  }

  void _activityChanged() {
    final preference =
        InstanceActivityPreferences.preference(db, InstanceActivity.music);
    final previous = _musicInstancePreference;
    if (previous != null &&
        previous.primaryChoice == preference.primaryChoice &&
        listEquals(previous.backups, preference.backups)) {
      return;
    }
    _musicInstancePreference = preference;
    reset(preserveJoined: false);
    schedule();
  }

  bool _matchesActivity(BackendPlayback route, ActivityInstanceRoute fresh) =>
      route.matches(fresh.primary) &&
      (route.activityRoute?.sameDestinations(fresh) ??
          !fresh.requiresScopedPlayback);

  Future<ActivityInstanceRoute?> _activityFor(Video entry, IDbClient database) {
    if (!player.admitsMusicStandby(entry)) return Future.value(null);
    final source = CachedMusicPlayback.of(entry)?.account ?? entry.watchSource;
    final origin = source?.resolve(database);
    if (source != null && origin == null) return Future.value(null);
    return ActivityInstanceRoute.resolve(database, InstanceActivity.music,
        publicContent: source == null && entry.canRoutePublicly,
        originatingAccount: origin,
        recentlyFailed: service.backendHealth.hasRecentInstanceStartupFailure);
  }

  Future<Video?> _downloadedOpening(Video entry, IDbClient database,
      ActivityInstanceRoute activity, bool Function() current) async {
    bool admitted() => current() && activity.isCurrentPrimary();
    if (musicPrefersServer(database, entry)) return null;
    final saved = await player._prepareLocalPlayback(
        database: database,
        video: entry,
        server: activity.primary,
        requireSelectedAccount: !activity.requiresScopedPlayback,
        audioOnly: true,
        music: true,
        isCurrent: admitted);
    if (saved == null || !admitted()) return null;
    return activity.requiresScopedPlayback
        ? saved.copyWith(
            playbackConnection:
                BackendPlayback(activity.primary, activityRoute: activity))
        : saved;
  }

  bool _hasCurrentRetryLimit(BackendPlayback route, IDbClient database) =>
      route.server.backendSelector?.automaticFallback != true ||
      route.backendRetryLimit ==
          PlaybackInstanceFallback.backendRetries(database);

  Future<IdedVideo?> _prepare(_AdjacentSong song,
      {MusicPreparationToken? token}) {
    song.receivedMetadata = false;
    song.metadataDenial = null;
    return MusicStartupPriority.runUnselected(() =>
        MusicStartupBudget.speculate(() => MusicPlaybackTrace.withRole(
            MusicRequestRole.prefetch, () => _prepareAdjacent(song, token))));
  }

  Future<IdedVideo?> _prepareAdjacent(
      _AdjacentSong song, MusicPreparationToken? token) async {
    final entry = song.entry;
    final id = playbackQueueId(entry);
    final database = db;
    final profile = db.profileId;
    final proxy = NetworkProxy.instance.config;
    final api = service;
    final session = api.sessionRevision;
    bool current() =>
        _active &&
        player.admitsMusicStandby(entry) &&
        (token == null || _mayWarm(token) || _ownsPendingMetadata(song)) &&
        identical(_songs[id], song) &&
        identical(database, db) &&
        db.profileId == profile &&
        identical(proxy, NetworkProxy.instance.config);
    try {
      if (!current()) return null;
      IdedVideo? resolved;
      if (entry is DownloadedVideo) {
        if (entry.profileId != profile || !entry.audioOnly) return null;
        if (entry.explicitMusicDownload case final fingerprint?) {
          if (readyMusicDownload(database, entry.videoId,
                  fingerprint: fingerprint) ==
              null) {
            return null;
          }
        }
        if (isLocalMusicPlaybackId(entry.videoId)) {
          final track = localMusicTrackForPlayback(entry.videoId);
          if (track == null) return null;
          resolved = localMusicPlaybackEntry(track, profile, occurrenceId: id);
        } else {
          resolved = entry;
        }
      } else if (entry is Video &&
          (entry.explicitMusicDownload != null ||
              CachedMusicPlayback.of(entry) != null)) {
        resolved = await player._resolvePlaybackVideo(entry,
            audio: true, active: current);
      } else if (entry is Video && !isLocalMusicPlaybackId(entry.videoId)) {
        if (entry.watchSource?.isProvisionalPlaylistOrigin == true) return null;
        final activity = await _activityFor(entry, database);
        if (!current() || activity == null || !activity.isCurrentPrimary()) {
          return null;
        }
        final selected = activity.primary;
        final playing = player.state.currentlyPlaying;
        final route = playing?.playbackConnection ?? playing?.backendPlayback;
        if (route != null && !route.isAdmitted(database) ||
            route == null && token == null) return null;
        // The rolling worker already verified the bytes of any local
        // candidate before asking this method for a remote rendition.
        final saved = token != null
            ? null
            : await _downloadedOpening(entry, database, activity, current);
        if (!current()) return null;
        if (saved != null) {
          resolved = saved;
        } else {
          // Publishing even a resolved remote URL starts a speculative read
          // in the standby decoder. Saved and local sources resolve above.
          if (entry.downloadPlaybackOnly ||
              player.musicPrefetchNetworkPolicy.value !=
                  MusicPrefetchAdmission.allowed) {
            return null;
          }
          final cooldown = service.musicSpeculationCooldown(selected);
          if (cooldown != null) throw MusicPreparationCooldown(cooldown);
          final recent = recentlyPlayed;
          final cached = switch (song.source) {
            final Video prepared
                when !prepared.downloadPlaybackOnly &&
                    CachedMusicPlayback.of(prepared) == null =>
              prepared,
            _ =>
              recent != null && playbackQueueId(recent) == id ? recent : entry,
          };
          final connection =
              cached.playbackConnection ?? cached.backendPlayback;
          if (connection == null &&
              MusicAvailabilityHistory.forConnection(database, selected)
                  .recentlyMissing(entry.videoId)) {
            return null;
          }
          Future<Video> readMetadata() {
            final observer = VideoLoadObserver(
                isCurrent: current,
                onRetry: () {},
                usePreparedMusic:
                    !song.refreshOpening && api.canRetainMusicRequest(entry));
            if (activity.requiresScopedPlayback) {
              return api.getActivityVideo(entry.videoId, activity,
                  loadObserver: observer);
            }
            if (token != null) {
              return api.getCatalogSongVideo(entry.videoId, selected, observer,
                  () async {
                if (!current() ||
                    !BackendPlayback(selected)
                        .matches(await database.getCurrentlySelectedServer()) ||
                    !current()) {
                  throw StateError('The Music preparation route changed.');
                }
              });
            }
            return api.getMusicVideo(entry.videoId,
                onBackendRequest: (request) {
              // The active account may change between the local probe and
              // the metadata service choosing its request route.
              if (!current() || !request.matches(selected)) {
                throw StateError('The Music playback connection changed.');
              }
            }, loadObserver: observer);
          }

          final video = !song.refreshOpening &&
                  _admitsPreparedSource(entry, cached) &&
                  !cached.downloadPlaybackOnly &&
                  cached.adaptiveFormats != null &&
                  (cached.formatStreams != null ||
                      cached.playbackSourceId is MusicAlternateUpload) &&
                  connection != null &&
                  _matchesActivity(connection, activity) &&
                  _hasCurrentRetryLimit(connection, database)
              ? cached
              : await MusicStartupPriority.runBackground(
                  checkCurrent: () async {
                    if (!current()) {
                      throw StateError('The Music preparation route changed.');
                    }
                  },
                  hasForegroundOwner: () =>
                      _ownsPendingMetadata(song) && current(),
                  read: () async {
                    final request = HttpRequestCancellation.current;
                    if (request != null) _metadataRequests[song] = request;
                    song.readingMetadata = true;
                    try {
                      final response = await readMetadata();
                      song.receivedMetadata = true;
                      return response;
                    } on InvidiousServiceError catch (error) {
                      if (token != null &&
                          const {401, 403, 429}.contains(error.statusCode)) {
                        song.metadataDenial = (
                          error: error,
                          current: () async {
                            bool sameSession() =>
                                current() &&
                                identical(service, api) &&
                                api.sessionRevision == session &&
                                activity.isCurrentPrimary();
                            if (!sameSession()) return false;
                            try {
                              final fresh = await _activityFor(entry, database);
                              return sameSession() &&
                                  fresh != null &&
                                  fresh.isCurrentPrimary() &&
                                  activity.sameDestinations(fresh);
                            } catch (_) {
                              return false;
                            }
                          }
                        );
                      }
                      rethrow;
                    } finally {
                      song.readingMetadata = false;
                      if (identical(_metadataRequests[song], request)) {
                        _metadataRequests.remove(song);
                      }
                    }
                  });
          if (!current() || video.videoId != entry.videoId) return null;
          if (token != null && video.title == privateVideoString) {
            throw InvidiousServiceError('Video unavailable',
                statusCode: 404, errorCode: 'Video unavailable');
          }
          final loadedRoute = video.playbackConnection ?? video.backendPlayback;
          if (!current() ||
              !activity.isCurrentPrimary() ||
              route != null && !route.isAdmitted(database) ||
              loadedRoute == null ||
              !loadedRoute.matches(selected) ||
              !_hasCurrentRetryLimit(loadedRoute, database)) {
            return null;
          }
          resolved = video.preservingMusicMetadataFrom(entry);
        }
      }
      if (!current()) return null;
      song.source = resolved;
      song.refreshOpening = false;
      song.stage = token == null;
      _publish();
      return resolved;
    } catch (_) {
      if (token != null) rethrow;
      // Speculation never changes the playing item. A real selection can use
      // its ordinary retry, error, download and backend recovery paths.
      return null;
    }
  }

  bool _sameLocalSource(Video staged, Video fresh) {
    if (!staged.downloadPlaybackOnly) return false;
    return switch ((staged.playbackSourceId, fresh.playbackSourceId)) {
      (MatchedMusicFile a, MatchedMusicFile b) => identical(a.track, b.track),
      (SavedMusicFile a, SavedMusicFile b) => a.sameFile(b),
      (DownloadPlaybackSource a, DownloadPlaybackSource b) =>
        a.download == b.download &&
            admittedMusicDownload(staged) != null &&
            admittedMusicDownload(fresh) != null,
      _ => false,
    };
  }

  Future<Video?> forPlayback(Video entry, Video? downloaded) async {
    if (entry.explicitMusicDownload != null) {
      return player._explicitDownload(entry) == null ? null : entry;
    }
    final id = playbackQueueId(entry);
    final song = _songs[id];
    if (!_active ||
        song == null ||
        song.entry != entry ||
        player._originatingMusicTap?.retry == true) {
      return downloaded;
    }
    // A newly finished download wins immediately, even while a speculative
    // online request is still in flight. Keep native identity when it is the
    // same complete and freshly admitted saved rendition.
    IdedVideo? source = song.source;
    if (downloaded == null) {
      final join = _ownsPendingMetadata(song) ? _joinedMetadata : null;
      if (join != null && join.rolling) {
        try {
          source = await join.preparation.timeout(_rollingJoinGrace);
        } catch (error) {
          final denial = song.metadataDenial;
          final authoritative = denial != null &&
              identical(denial.error, error) &&
              _ownsPendingMetadata(song) &&
              await denial.current() &&
              _joinedMetadata == join;
          if (_joinedMetadata == join) releasePendingMetadata(join.budget);
          if (authoritative) rethrow;
          // Use the ordinary foreground route, including its server cooldown.
          return downloaded;
        }
      } else if (join != null) {
        source = await join.preparation;
      } else if (!song.speculativeMetadata &&
          !MusicStartupPriority.active.value &&
          song.preparation != null) {
        source = await song.preparation;
      }
    }
    if (source is! Video ||
        !_active ||
        !identical(_songs[id], song) ||
        !_admitsPreparedSource(entry, source)) {
      return downloaded;
    }
    // Matching metadata alone cannot promote a speculative replacement.
    if (source.playbackSourceId is MusicAlternateUpload &&
        song.preparedOpening == null) return downloaded;
    if (downloaded != null && !_sameLocalSource(source, downloaded)) {
      return downloaded;
    }
    if (downloaded == null && source.downloadPlaybackOnly) return null;
    if (CachedMusicPlayback.of(source) case final cached?) {
      final database = db;
      final activity = await _activityFor(entry, database);
      if (activity == null || !activity.isCurrentPrimary()) return downloaded;
      final selected = activity.primary;
      final owner = musicCacheOwnerDescriptor(selected);
      final available = owner != null &&
          cached.source(selected, source.videoId) != null &&
          await PlaybackCache.musicOpening(owner, source.videoId,
                  rendition: cached.rendition,
                  currentRangesOnly: cached.currentRangesOnly) ==
              MusicOpeningState.complete;
      return available &&
              activity.isCurrentPrimary() &&
              _active &&
              identical(_songs[id], song) &&
              identical(db, database)
          ? source
          : downloaded;
    }
    final route = source.playbackConnection ?? source.backendPlayback;
    if (route == null) return downloaded;
    final database = db;
    final activity = await _activityFor(entry, database);
    if (!_active ||
        !identical(_songs[id], song) ||
        !_admitsPreparedSource(entry, source) ||
        !identical(db, database) ||
        activity == null ||
        !activity.isCurrentPrimary() ||
        !_matchesActivity(route, activity) ||
        (downloaded == null &&
            CachedMusicPlayback.of(source) == null &&
            !_hasCurrentRetryLimit(route, database))) {
      return downloaded;
    }
    return source;
  }
}
