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
        unawaited(_writeSuspendedMusic(owner._musicRequests
            .encodeWithSession(snapshot.encode(portableArtwork: true))));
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
      final value = jsonDecode(saved.encode(portableArtwork: true))
          as Map<String, dynamic>;
      final original = jsonDecode(raw) as Map<String, dynamic>;
      if (original[_musicRequestsPayload] case final requests?) {
        value[_musicRequestsPayload] = requests;
      }
      value['ownerProfileId'] = database.profileId;
      unawaited(_writeSuspendedMusic(jsonEncode(value)));
    }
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
            active.ownerProfileId == dismissed!.ownerProfileId &&
            active.currentId == dismissed.currentId &&
            PlayerCubit._isMusicSession(active, database);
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
