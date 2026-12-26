part of 'player.dart';

/// Timed preview text for the current recording, independent of decoder progress.
extension MusicSeekLyrics on PlayerCubit {
  bool get _canReadMusicSeekLyrics =>
      !isClosed &&
      !_isDisposing &&
      !_switchingProfile &&
      !_sessionTransitionPending &&
      state.isAudio &&
      !state.isHidden &&
      !state.isClosing &&
      !state.hasEditedDownloadTimeline &&
      openingMusicEntry == null;

  /// Returns the line at a proposed seek without advancing the decoder lyric.
  String? musicLyricAt(Duration position) {
    if (!_canReadMusicSeekLyrics) return null;
    final resolved = _resolvedMusicLyrics;
    final local = _localSeekLyrics;
    final MusicLyrics lyrics;
    final Duration delay;
    if (resolved != null &&
        resolved.owner == _statusOwner(state) &&
        resolved.mayRead()) {
      lyrics = resolved.lyrics;
      delay = resolved.delay;
    } else if (local != null && local.mayRead()) {
      lyrics = local.lyrics;
      delay = local.delay;
    } else {
      return null;
    }
    final cue = currentMusicCueAt(lyrics, position, delay);
    if (cue == null || cue.text == null) return null;
    return _seekLyricPreferences.syncedCueText(lyrics, cue.index);
  }

  /// Prepare once per gesture. Only an open reader or locally held lyrics are
  /// sources for a preview. Pointer updates never initiate a provider request.
  Future<void> prepareMusicSeekLyrics() async {
    try {
      await _prepareMusicSeekLyrics();
    } on Exception {
      // A failed optional read leaves the seek and its clock available.
    }
  }

  Future<void> _prepareMusicSeekLyrics() async {
    final pending = _pendingSeekLyrics;
    if (pending != null && pending.mayRead()) {
      await pending.read;
      return;
    }
    final revision = ++_seekLyricsRevision;
    _localSeekLyrics = null;
    if (!_canReadMusicSeekLyrics) return;
    final playback = _statusOwner(state);
    final resolved = _resolvedMusicLyrics;
    if (resolved != null && resolved.owner == playback && resolved.mayRead()) {
      _seekLyricPreferences = MusicLyricsReaderPreferences.forDatabase(db);
      return;
    }
    final video = state.currentlyPlaying?.soundingMusicVersion;
    final offline = state.offlineCurrentlyPlaying;
    final id = video?.videoId ?? offline?.videoId;
    final metadata = video?.musicMetadata ?? offline?.musicMetadata;
    if (id == null || metadata == null) return;
    final database = db;
    final profile = database.profileId;
    final app = settings.appCubit;
    final session = app.state.sessionRevision;
    final original = state.currentlyPlaying;
    bool current() {
      final playing = state.currentlyPlaying;
      return revision == _seekLyricsRevision &&
          _canReadMusicSeekLyrics &&
          identical(database, db) &&
          _statusOwner(state) == playback &&
          !app.isClosed &&
          app.state.profileId == profile &&
          !app.state.globalLoading &&
          !app.state.sessionRecoveryRequired &&
          app.state.sessionRevision == session &&
          playing?.videoId == original?.videoId &&
          identical(playing?.playbackSourceId, original?.playbackSourceId) &&
          state.offlineCurrentlyPlaying?.videoId == offline?.videoId &&
          state.offlineCurrentlyPlaying?.storageUri == offline?.storageUri;
    }

    if (!current()) return;
    final owner = database.forProfile(profile);
    final local = isLocalMusicPlaybackId(id);
    final source =
        local ? localMusicLyricSource(id, offline?.storageUri) : null;
    bool mayRead() => current() && (!local || source?.mayRead() == true);
    if (!mayRead()) return;
    final MusicLyrics? lyrics;
    if (source != null) {
      final track = source.track;
      final authoring = LocalMusicLyricsAuthoring.forTrack(
          database: owner, track: track, isCurrent: mayRead);
      // Android document providers may fetch the file remotely. A scrub can
      // reuse authored words or an open reader without opening that file.
      if (track.isDocumentProvider) {
        lyrics = authoring?.load(source: '');
      } else {
        final read = loadLocalMusicLyrics(
            track,
            track.durationMs > 0
                ? Duration(milliseconds: track.durationMs)
                : null,
            authoring: authoring);
        _pendingSeekLyrics = (mayRead: mayRead, read: read);
        try {
          lyrics = await read;
        } finally {
          if (identical(_pendingSeekLyrics?.read, read)) {
            _pendingSeekLyrics = null;
          }
        }
      }
    } else {
      lyrics = MusicLyricsCorrections(owner).read(id)?.lyrics ??
          MusicOfflineLyrics(owner).read(id,
              track: metadata,
              durationSeconds: video?.lengthSeconds ?? offline?.lengthSeconds);
    }
    if (lyrics == null || lyrics.kind != MusicLyricsKind.synced || !mayRead()) {
      return;
    }
    final timing =
        MusicLyricsTimingPreference(owner, local ? localMusicTrackId(id) : id);
    final delay = Duration(milliseconds: timing.read());
    _seekLyricPreferences = MusicLyricsReaderPreferences.forDatabase(owner);
    _localSeekLyrics = (lyrics: lyrics, delay: delay, mayRead: mayRead);
  }
}
