part of 'player.dart';

extension on PlayerCubit {
  void _suspendMusicForWatch() {
    final owner = PlayerCubit._sessionOwner;
    final database = _profileDatabase;
    if (owner != null &&
        owner._profileDatabase.profileId != database.profileId) {
      return;
    }
    if (owner != null &&
        !owner.isClosed &&
        !owner._switchingProfile &&
        !owner.state.isHidden &&
        !owner.state.isClosing &&
        !owner._sessionTransitionPending &&
        owner._inMusicQueue) {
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
    if (_suspendedMusicValue?.isNotEmpty == true ||
        (owner?.state.hasVideo == true && !owner!._inMusicQueue)) {
      return;
    }
    final saved = savedSession;
    // A TV playback route can already be disposed when Watch is opened.
    if (saved != null && PlayerCubit._isMusicSession(saved, database)) {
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

  Future<void> _writeSuspendedMusic(String value) {
    final database = _profileDatabase;
    final profile = database.profileId;
    final held = PlayerCubit._suspendedMusicForProfile(db);
    final change = (write: Object(), value: value);
    held[profile] = change;
    PlayerCubit._suspendedMusicChanges.value++;
    return PlayerCubit._queueSessionWrite(() async {
      final remember = PlayerCubit._remembersMusicQueue(database);
      if (remember || value.isEmpty) {
        await database
            .saveSetting(SettingsValue(suspendedMusicSessionSetting, value));
        if (identical(held[profile]?.write, change.write)) {
          held.remove(profile);
        }
      }
    }).catchError((Object _) {});
  }
}
