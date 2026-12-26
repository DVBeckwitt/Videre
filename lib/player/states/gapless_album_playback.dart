part of 'audio_player.dart';

typedef _AlbumBoundary = ({
  String successor,
  int source,
  int occurrence,
  int queue,
  int intent,
  String outgoingFile,
  String nextFile,
  int? nextBytes,
  DateTime? nextModified,
});

class _AlbumSuccessor {
  _AlbumSuccessor(this.key, this.decoder, this.source, this.nativeRevision,
      this.cachedEntry);

  final _AlbumBoundary key;
  final AudioPlayer decoder;
  final ProgressiveAudioSource source;
  final int nativeRevision;
  final Video? cachedEntry;
  bool committing = false;
  bool restoring = false;
  bool seekable = false;
  _MusicDecoderSeek? lastSeek;
}

class _GaplessAlbumPlayback {
  _GaplessAlbumPlayback(this.owner);

  final AudioPlayerCubit owner;
  StreamSubscription<queue.PlayerState>? _changes;
  _AlbumSuccessor? _armed;
  _AlbumBoundary? _attempted;
  AudioPlayer? _probe;
  bool _editing = false;
  bool _closed = false;

  void listen() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    _changes = owner.player.stream.listen((_) => refresh());
    owner.player.musicAbRepeat.addListener(refresh);
    LocalMusicLibrary.instance.addListener(refresh);
  }

  void close() {
    _closed = true;
    if (_changes != null) {
      unawaited(_changes!.cancel());
      owner.player.musicAbRepeat.removeListener(refresh);
      LocalMusicLibrary.instance.removeListener(refresh);
    }
    invalidate();
  }

  bool _sameOutput(
      AudioPlayer decoder, IdedVideo entry, LocalMusicTrack? track) {
    final tuning = owner.player.playbackTuningFor(entry);
    final nextTag = track == null
        ? null
        : (occurrenceId: playbackQueueId(entry), replayGain: track.replayGain);
    return track?.isCueTrack != true &&
        decoder.speed == tuning.speed &&
        decoder.pitch == pitchFactorForSemitones(tuning.pitch) &&
        decoder.androidMusicGain == owner._musicGainFor(nextTag) &&
        !owner._silenceSkippingOrUpdating &&
        !owner.player.musicSound.enabled &&
        owner.settings.state.musicAudioOffload !=
            MusicAudioOffload.whenSupported;
  }

  _AlbumBoundary? _key(AudioPlayer decoder, IdedVideo? successor) {
    final current = owner.state.offlineVideo ?? owner.state.video;
    final source = decoder.audioSource;
    if (_closed ||
        _changes == null ||
        !owner._ownsParentPlayback ||
        !owner._sourceAdmitted ||
        owner._loadingGeneration != null ||
        owner._terminalErrorSent ||
        !owner._wantsToPlay ||
        owner._focusInterrupted ||
        owner._abRepeat.isActive ||
        owner._transition.manualFade != null ||
        current == null ||
        source is! ProgressiveAudioSource ||
        successor == null) {
      return null;
    }
    final currentTrack = localMusicTrackForPlayback(current.videoId);
    final track = localMusicTrackForPlayback(successor.videoId);
    final device = isLocalMusicPlaybackId(current.videoId);
    final cached = successor is Video
        ? owner.player.nativeCachedAlbumEntry(successor)
        : null;
    final outgoingFile = switch (current) {
      DownloadedVideo() =>
        device ? currentTrack?.uri : _downloadFingerprint(current),
      Video() when cached != null => source.uri.toString(),
      _ => null,
    };
    final nextFile = switch (successor) {
      DownloadedVideo() =>
        device ? track?.uri : _downloadFingerprint(successor),
      Video() => _cacheFingerprint(cached),
      _ => null,
    };
    if (outgoingFile == null ||
        nextFile == null ||
        currentTrack?.isCueTrack == true ||
        (device && source.uri.toString() != outgoingFile) ||
        (current is DownloadedVideo &&
            !const {'file', 'content'}.contains(source.uri.scheme)) ||
        !_sameOutput(decoder, successor, track)) {
      return null;
    }
    final player = owner.player;
    return (
      successor: playbackQueueId(successor),
      source: owner._sourceLoadRevision,
      occurrence: player.playbackOccurrenceRevision,
      queue: player.musicQueueRevision,
      intent: player.transportIntentRevision,
      outgoingFile: outgoingFile,
      nextFile: nextFile,
      nextBytes: track?.sizeBytes,
      nextModified: track?.dateModified,
    );
  }

  String? _cacheFingerprint(Video? entry) {
    final pin = CachedMusicPlayback.of(entry);
    return pin == null ? null : '${pin.owner}:${pin.rendition}';
  }

  String? _downloadFingerprint(DownloadedVideo entry) {
    final file = verifiedAlbumDownload(db, entry);
    return file == null ? null : musicDownloadFingerprint(file);
  }

  void refresh() {
    if (_changes == null || _closed || _armed?.committing == true) return;
    final decoder = owner.audioPlayer;
    if (decoder == null) return;
    final entry = owner.player.nativeAlbumSuccessor;
    final key = _key(decoder, entry);
    final armed = _armed;
    if (armed != null) {
      if (awaitingBoundary(decoder)) {
        observe(decoder, decoder.playbackEvent);
      } else if (!_editing &&
          (!identical(armed.decoder, decoder) || armed.key != key)) {
        unawaited(_remove(armed, index: 1));
      }
      return;
    }
    if (_editing ||
        key == null ||
        key == _attempted ||
        !decoder.playing ||
        decoder.processingState != ProcessingState.ready ||
        decoder.sequence.length != 1) {
      return;
    }
    final remaining = (decoder.duration ?? Duration.zero) - decoder.position;
    if (remaining < const Duration(seconds: 2)) return;
    _attempted = key;
    _editing = true;
    unawaited(_prepare(decoder, entry!, key));
  }

  static bool _compatible(
      Map<String, dynamic> current, Map<String, dynamic> next) {
    bool trims(Map<String, dynamic> format) =>
        (format['encoderDelay'] as int? ?? 0) > 0 ||
        (format['encoderPadding'] as int? ?? 0) > 0;
    final mime = current['mime'];
    // Media3's AAC format can advertise an encoder delay without removing the
    // final frame's padding. The captured join still contained those samples.
    return (const {'audio/raw', 'audio/flac'}.contains(mime) ||
            (mime == 'audio/mpeg' && trims(current) && trims(next))) &&
        current['mime'] == next['mime'] &&
        current['sampleRate'] is int &&
        (current['sampleRate'] as int) > 0 &&
        current['sampleRate'] == next['sampleRate'] &&
        current['channels'] is int &&
        (current['channels'] as int) > 0 &&
        current['channels'] == next['channels'] &&
        current['pcmEncoding'] == next['pcmEncoding'];
  }

  Future<void> _prepare(
      AudioPlayer decoder, IdedVideo entry, _AlbumBoundary key) async {
    bool current() =>
        identical(owner.audioPlayer, decoder) &&
        _key(decoder, owner.player.nativeAlbumSuccessor) == key;
    AudioPlayer? probe;
    try {
      final mounted = await decoder.getAndroidPlaylistItem();
      if (mounted == null || !current()) return;
      final cached =
          entry is Video ? owner.player.nativeCachedAlbumEntry(entry) : null;
      if (entry is Video && cached == null) return;
      if (kDebugMode && cached != null) {
        log.fine('Probing an exact cached album successor');
      }
      final storage = DownloadStorage();
      DownloadedVideo? download;
      String? nextProof;
      if (entry is DownloadedVideo && !isLocalMusicPlaybackId(entry.videoId)) {
        final outgoing = owner.state.offlineVideo!;
        final saved = verifiedAlbumDownload(db, outgoing);
        download = verifiedAlbumDownload(db, entry);
        if (saved == null || download == null) return;
        final proofs = await Future.wait([
          storage.audioFileProof(saved, verifyCompletion: true),
          storage.audioFileProof(download, verifyCompletion: true),
        ]).timeout(const Duration(seconds: 4));
        if (!current() || proofs[0] == null || proofs[1] == null) return;
        nextProof = proofs[1];
        final uri =
            saved.storageUri ?? Uri.file(await saved.effectivePath).toString();
        final active = decoder.audioSource;
        if (!current() ||
            active is! ProgressiveAudioSource ||
            active.uri.toString() != uri) {
          return;
        }
      }
      final resolved = await resolveAudioPlaybackSources(
          video: cached,
          offlineVideo: entry is DownloadedVideo ? entry : null,
          sessionId: 'album:${key.source}',
          isCurrent: current);
      final next = resolved?.sources.singleOrNull;
      if (!current() || next is! ProgressiveAudioSource) return;
      if (!(cached == null
          ? const {'content', 'file'}.contains(next.uri.scheme)
          : next.uri.scheme == 'videre-cache')) {
        return;
      }
      probe = _probe = owner._newDecoder(entry);
      // Probe in isolation. A missing, unrecognized or revoked next file must
      // never be installed on the currently playing Android decoder.
      await probe.setAudioSource(next).timeout(const Duration(seconds: 4));
      final format = await probe.getAndroidPlaylistItem();
      if (kDebugMode && format != null) {
        String describe(Map<String, dynamic> item) =>
            '${item['mime']}, ${item['sampleRate']} Hz, '
            '${item['channels']} channels, delay ${item['encoderDelay']}, '
            'padding ${item['encoderPadding']}';
        log.fine(() => 'Album decoder formats '
            '${describe(mounted)} -> ${describe(format)}');
      }
      if (format == null || !current() || !_compatible(mounted, format)) {
        return;
      }
      if (download != null &&
          (await storage.audioFileProof(download) != nextProof || !current())) {
        return;
      }
      final revision = mounted['nativeRevision'];
      if (revision is! int) return;
      final source = ProgressiveAudioSource(next.uri,
          tag: next.tag, playbackCache: next.playbackCache);
      if (cached != null &&
          (!await decoder.prepareAndroidCachedAlbumSuccessor(source,
                  nativeRevision: revision) ||
              !current())) {
        return;
      }
      final slot = _AlbumSuccessor(key, decoder, source, revision, cached);
      if (!await decoder.appendAndroidLocalSuccessor(source,
          nativeRevision: revision)) {
        return;
      }
      _armed = slot;
      if (kDebugMode) {
        log.fine(cached == null
            ? 'Native album successor appended from a local file'
            : 'Native album successor appended from the verified cache snapshot');
      }
      if (!current() && !awaitingBoundary(decoder)) {
        await _remove(slot, index: 1);
      }
    } catch (error) {
      log.fine(
          'Could not prepare native album successor (${error.runtimeType})');
    } finally {
      if (probe != null && identical(_probe, probe)) {
        _probe = null;
        owner._retire(probe.dispose());
      }
      _editing = false;
      refresh();
    }
  }

  bool awaitingBoundary(AudioPlayer decoder) =>
      identical(_armed?.decoder, decoder) &&
      (_armed?.restoring == true || decoder.playbackEvent.currentIndex == 1);

  int? indexForSeek(AudioPlayer decoder, _MusicDecoderSeek seek) {
    final slot = _armed;
    if (slot == null ||
        !identical(slot.decoder, decoder) ||
        slot.key.occurrence != owner.player.playbackOccurrenceRevision ||
        slot.key.source != owner._sourceLoadRevision) {
      return null;
    }
    slot.lastSeek = seek;
    return 0;
  }

  void observe(AudioPlayer decoder, PlaybackEvent event) {
    final slot = _armed;
    if (slot == null ||
        slot.committing ||
        slot.lastSeek?.inFlight == true ||
        !identical(slot.decoder, decoder) ||
        event.currentIndex != 1) {
      return;
    }
    slot.committing = true;
    unawaited(_commit(slot));
  }

  Future<void> _commit(_AlbumSuccessor slot) async {
    final seek = slot.lastSeek;
    bool sameSeek() => identical(slot.lastSeek, seek);
    try {
      final item = await slot.decoder.getAndroidPlaylistItem();
      if (seek != null &&
          sameSeek() &&
          item?['nativeRevision'] == slot.nativeRevision &&
          item?['index'] == 0) {
        slot.committing = false;
        return;
      }
      slot.seekable = item?['seekable'] == true;
      if (sameSeek() &&
          item?['nativeRevision'] == slot.nativeRevision &&
          item?['automaticIndex'] == 1 &&
          item?['index'] == 1 &&
          identical(slot, _armed) &&
          identical(slot.decoder, owner.audioPlayer) &&
          _key(slot.decoder, owner.player.nativeAlbumSuccessor) == slot.key &&
          owner.player.advanceNativeAlbumTrack(slot.key.successor,
              occurrenceRevision: slot.key.occurrence,
              queueRevision: slot.key.queue,
              cachedEntry: slot.cachedEntry)) {
        if (kDebugMode) log.fine('Automatic native album transition admitted');
        return;
      }
    } catch (error) {
      log.fine(
          'Could not confirm native album boundary (${error.runtimeType})');
    }
    if (!identical(slot, _armed) || _closed) return;
    if (!sameSeek()) {
      slot.committing = false;
      refresh();
      return;
    }
    slot.restoring = true;
    owner._stopStallWatch();
    bool outgoingStillOwnsDecoder() =>
        identical(slot, _armed) &&
        identical(slot.decoder, owner.audioPlayer) &&
        !owner._terminalErrorSent &&
        owner._ownsParentPlayback &&
        slot.key.source == owner._sourceLoadRevision &&
        slot.key.occurrence == owner.player.playbackOccurrenceRevision;
    try {
      await slot.decoder.pause();
      if (outgoingStillOwnsDecoder() && sameSeek()) {
        // A repeat change during the boundary can replay the outgoing track.
        // Restore its native index before the ordinary EOF handler seeks it.
        final end = owner.state.audioLength;
        final tail = end > const Duration(milliseconds: 100)
            ? end - const Duration(milliseconds: 100)
            : Duration.zero;
        await slot.decoder.seek(tail, index: 0);
        if (outgoingStillOwnsDecoder() && sameSeek()) {
          await slot.decoder.trimAndroidLocalSuccessor(slot.source,
              nativeRevision: slot.nativeRevision, removePrevious: false);
        }
      }
    } catch (error) {
      log.fine('Could not restore album source (${error.runtimeType})');
    }
    final ownsDecoder = outgoingStillOwnsDecoder();
    if (ownsDecoder && !sameSeek()) {
      slot.committing = false;
      slot.restoring = false;
      if (slot.decoder.sequence.length == 1) {
        _armed = null;
        _attempted = null;
      }
      if (owner._wantsToPlay &&
          !owner._focusInterrupted &&
          owner.player.shouldStartPlayback) {
        owner.play();
      }
      refresh();
      return;
    }
    if (identical(slot, _armed)) _armed = null;
    if (ownsDecoder) {
      owner._completedSourceRevision = slot.key.source;
      owner.player.setEvent(const MediaEvent(state: MediaState.completed));
    }
  }

  bool adopt(IdedVideo entry, Duration? startAt) {
    final slot = _armed;
    final track = localMusicTrackForPlayback(entry.videoId);
    final nextFile = switch (entry) {
      DownloadedVideo() => isLocalMusicPlaybackId(entry.videoId)
          ? track?.uri
          : _downloadFingerprint(entry),
      Video() => _cacheFingerprint(entry),
      _ => null,
    };
    if (slot == null ||
        !slot.committing ||
        !identical(slot.decoder, owner.audioPlayer) ||
        owner.player.playbackOccurrenceRevision != slot.key.occurrence + 1 ||
        owner.player.transportIntentRevision != slot.key.intent ||
        !owner.player.isAutomaticMusicHandoffTo(slot.key.successor) ||
        playbackQueueId(entry) != slot.key.successor ||
        (startAt ?? Duration.zero) != Duration.zero ||
        nextFile != slot.key.nextFile) {
      return false;
    }
    final decoder = slot.decoder;
    _armed = null;
    owner._sourceLoadRevision++;
    owner._completedSourceRevision = null;
    owner._seekAwayFromEofRevision = null;
    owner._loadingGeneration = null;
    owner._sourceAdmitted = true;
    final tag = slot.source.tag;
    owner._localMusicSources[decoder] = tag is LocalMusicSourceTag ? tag : null;
    owner.player.setAndroidMusicResumeSource(
        occurrence: slot.key.successor,
        video: owner.state.video,
        offlineVideo: owner.state.offlineVideo,
        usingSavedDownload: false);
    if (track?.isDocumentProvider == true) {
      owner.player.reportProviderSeekability(
          slot.key.successor, owner._parentPlaybackGeneration, track!.uri,
          canSeek: slot.seekable);
    }
    unawaited(_remove(slot, index: 0));
    return true;
  }

  void invalidate() {
    if (_probe case final probe?) {
      _probe = null;
      owner._retire(probe.dispose());
    }
    final slot = _armed;
    _armed = null;
    if (slot != null && slot.decoder.playbackEvent.currentIndex == 0) {
      unawaited(_remove(slot, index: 1));
    }
  }

  Future<void> _remove(_AlbumSuccessor slot, {required int index}) async {
    _editing = true;
    try {
      final decoder = slot.decoder;
      final removed = await decoder.trimAndroidLocalSuccessor(slot.source,
          nativeRevision: slot.nativeRevision, removePrevious: index == 0);
      if (identical(_armed, slot)) {
        if (removed ||
            !identical(decoder, owner.audioPlayer) ||
            decoder.sequence.length != 2 ||
            decoder.processingState == ProcessingState.completed) {
          _armed = null;
          if (removed) _attempted = null;
        } else {
          observe(decoder, decoder.playbackEvent);
          // A boundary event can be queued behind the native trim response.
          // Retain the reservation so that event can reconcile the queue.
          return;
        }
      }
    } catch (error) {
      log.fine(
          'Could not trim the native album playlist (${error.runtimeType})');
    } finally {
      _editing = false;
    }
    refresh();
  }
}
