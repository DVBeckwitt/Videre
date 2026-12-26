part of 'player.dart';

extension on PlayerCubit {
  bool _isIntentionalMusicOccurrence(PlayerState queue, IdedVideo entry) =>
      _musicHistoryEntries.contains(playbackQueueId(entry)) ||
      (queue.videos.isNotEmpty && queue.videos.every(_isMusicEntry)) ||
      (queue.offlineVideos.isNotEmpty &&
          queue.offlineVideos.every(_isMusicOnlyDownload));

  bool _isMusicOnlyDownload(DownloadedVideo? entry) =>
      entry?.audioOnly == true && _isMusicEntry(entry);

  void _suspendMusicForWatch({bool liveOnly = false}) {
    final owner = PlayerCubit._sessionOwner;
    final database = _profileDatabase;
    final persistence = database.playbackSessionPersistence;
    if (persistence.resetting) return;
    if (owner != null &&
        !identical(
            owner._profileDatabase.playbackSessionPersistence, persistence)) {
      return;
    }
    if (owner != null &&
        !owner.isClosed &&
        !owner._switchingProfile &&
        !owner.state.isHidden &&
        !owner.state.isClosing &&
        !owner._sessionTransitionPending &&
        owner._inMusicQueue) {
      final current =
          owner.state.currentlyPlaying ?? owner.state.offlineCurrentlyPlaying;
      if (current == null ||
          owner._sessionHistoryRevision != persistence.resetRevision ||
          !owner._isIntentionalMusicOccurrence(owner.state, current)) {
        return;
      }
      final snapshot = owner._makeSessionSnapshot(owner.state,
          namedQueueId: owner._activeNamedMusicQueueId,
          pinMusicDownloads: true);
      if (snapshot != null) {
        // Named queues still receive their regular last-position update.
        unawaited(owner._saveSession(owner.state));
        final data = snapshot.toJson(portableArtwork: true)
          ..addAll(owner._musicRequests.captureSessionFields());
        unawaited(_writeSuspendedMusic(jsonEncode(data)));
      }
      return;
    }
    if (liveOnly ||
        _suspendedMusicValue?.isNotEmpty == true ||
        (owner?.state.hasVideo == true && !owner!._inMusicQueue)) {
      return;
    }
    final saved = savedSession;
    // A TV playback route can already be disposed when Watch is opened.
    if (saved != null &&
        PlayerCubit._isMusicSession(saved, database) &&
        (saved.musicHistoryEntries?.contains(saved.currentId) == true ||
            (saved.videos.isNotEmpty && saved.videos.every(_isMusicEntry)) ||
            (saved.offlineIds.isNotEmpty &&
                saved.offlineIds.every((id) {
                  if (isLocalMusicPlaybackId(id)) return true;
                  final source = savedDownloadSourceId(id);
                  return source != null &&
                      _isMusicOnlyDownload(
                          database.getDownloadByVideoId(source));
                })))) {
      final raw = database.getSettings(playbackSessionSetting)?.value;
      if (raw == null) return;
      final value = saved.toJson(portableArtwork: true);
      final original = jsonDecode(raw) as Map<String, dynamic>;
      if (original[_musicRequestsPayload] case final requests?) {
        value[_musicRequestsPayload] = requests;
      }
      value['ownerProfileId'] = database.profileId;
      unawaited(_writeSuspendedMusic(jsonEncode(value)));
    }
  }

  bool _sameSuspendedQueue(
      PlaybackSession active, PlaybackSession paused, IDbClient database) {
    Object onlineSource(Video video) {
      final cached = CachedMusicPlayback.of(video);
      return (
        occurrence: playbackQueueId(video),
        videoId: video.videoId,
        account: video.watchSource,
        download: video.explicitMusicDownload,
        cache: cached == null
            ? null
            : (
                cached.owner,
                cached.rendition,
                cached.account,
                cached.currentRangesOnly
              ),
      );
    }

    return active.ownerProfileId == paused.ownerProfileId &&
        active.currentId == paused.currentId &&
        active.namedQueueId == paused.namedQueueId &&
        active.playlistReference == paused.playlistReference &&
        active.localSelectionId == paused.localSelectionId &&
        listEquals(active.played, paused.played) &&
        listEquals(active.next, paused.next) &&
        listEquals(active.offlineIds, paused.offlineIds) &&
        listEquals(active.videos.map(onlineSource).toList(),
            paused.videos.map(onlineSource).toList()) &&
        active.offlineIds.every((id) {
          final stored = active.offlineFingerprints[id];
          final parked = paused.offlineFingerprints[id];
          if (stored == parked) return true;
          // Suspending can pin a download that the regular session left
          // unpinned. Check that both still refer to the same saved file.
          final sourceId = savedDownloadSourceId(id);
          return stored == null &&
              parked != null &&
              sourceId != null &&
              readyAudioDownload(database, sourceId, fingerprint: parked) !=
                  null;
        });
  }

  Future<void> _writeSuspendedMusic(String value,
      {PlaybackSession? dismissed}) {
    final database = _profileDatabase;
    final persistence = database.playbackSessionPersistence;
    if (persistence.resetting) return Future.value();
    final change = (write: Object(), value: value);
    persistence.heldMusic = change;
    final write = PlayerCubit._queueSessionWrite(() async {
      final remember = PlayerCubit._remembersMusicQueue(database);
      if (remember || value.isEmpty) {
        final active = dismissed == null
            ? null
            : PlaybackSession.decode(
                database.getSettings(playbackSessionSetting)?.value);
        // A TV Music route can be dismissed before any Watch route replaces
        // its ordinary playback checkpoint. Remove that matching duplicate.
        final clearDuplicate = active != null &&
            PlayerCubit._isMusicSession(active, database) &&
            _sameSuspendedQueue(active, dismissed!, database);
        await database.saveSettings([
          SettingsValue(suspendedMusicSessionSetting, value),
          if (clearDuplicate) SettingsValue(playbackSessionSetting, ''),
        ]);
        if (identical(persistence.heldMusic?.write, change.write)) {
          persistence.heldMusic = null;
        }
      }
    }).catchError((Object _) {});
    PlaybackSessionPersistence.revision.value++;
    return write;
  }
}
