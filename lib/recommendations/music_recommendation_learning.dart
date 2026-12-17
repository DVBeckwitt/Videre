part of 'recommendation_service.dart';

const _music = RecommendationDomain.music;

extension MusicRecommendationLearning on RecommendationService {
  List<IgnoredMusicSong> get ignoredMusicSongs =>
      _read(_music).ignoredMusicSongs;

  DateTime? get exactMusicUndoSince {
    final earliest = _read(_music).musicReplay?.earliestMs;
    return earliest == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(earliest);
  }

  bool isMusicSongIgnored(Video video) => _matchesIgnored(
      _read(_music).ignoredMusicSongs, MusicLearningRecording.of(video));

  IgnoredMusicSong? ignoredMusicSong(Video video) {
    final recording = MusicLearningRecording.of(video);
    return ignoredMusicSongs
        .where((song) => song.recording.matches(recording))
        .firstOrNull;
  }

  Future<UndoMusicDismissal?> ignoreMusicSong(Video video) {
    final token = generation(_music);
    return _serialized(() async {
      if (!_valid(_music, token)) return null;
      final snapshot = _read(_music);
      final song = IgnoredMusicSong.of(video, snapshot.revision + 1);
      if (IgnoredMusicSong.tryParse(song.toJson()) == null ||
          _matchesIgnored(snapshot.ignoredMusicSongs, song.recording)) {
        return null;
      }
      if (snapshot.ignoredMusicSongs.length >= maximumIgnoredSongs) {
        throw const FormatException('The ignored songs list is full');
      }
      final saved = await _changeIgnoredMusicSongs(
          snapshot, [...snapshot.ignoredMusicSongs, song], token);
      return saved ? () => _restoreIgnoredMusicSong(song, token) : null;
    });
  }

  Future<bool> restoreMusicSongLearning(IgnoredMusicSong song) =>
      _restoreIgnoredMusicSong(song, generation(_music));

  Future<bool> _restoreIgnoredMusicSong(IgnoredMusicSong song, int token) =>
      _serialized(() async {
        if (!_valid(_music, token)) return false;
        final snapshot = _read(_music);
        final songs = snapshot.ignoredMusicSongs
            .where((item) =>
                item.recording.id != song.recording.id ||
                item.revision != song.revision)
            .toList();
        if (songs.length == snapshot.ignoredMusicSongs.length) return false;
        return _changeIgnoredMusicSongs(snapshot, songs, token);
      });

  Future<bool> _changeIgnoredMusicSongs(RecommendationSnapshot snapshot,
      List<IgnoredMusicSong> songs, int token) async {
    final hadSession = _sessionContexts.containsKey(_music);
    final previousReplay = _searchHistoryAllowed
        ? snapshot.musicReplay
        : snapshot.musicReplay?.withoutSearchEvidence();
    final changed = [
      ...snapshot.ignoredMusicSongs.where((old) => !songs.contains(old)),
      ...songs.where((song) => !snapshot.ignoredMusicSongs.contains(song)),
    ];
    final rebuild = previousReplay != null &&
        previousReplay.steps
            .any((step) => _matchesIgnored(changed, step.recording));
    final replay = previousReplay ??
        MusicLearningReplay(
            _clock().millisecondsSinceEpoch, const {}, const []);
    final state = rebuild
        ? await _replayMusic(replay.baseline, replay.steps, songs, token)
        : snapshot.state;
    if (!_valid(_music, token) || _read(_music).encode() != snapshot.encode()) {
      return false;
    }
    final durable = {...state};
    final anchor = rebuild ? durable.remove('sessionAnchor') : null;
    await _write(
        _music,
        snapshot.copyWith(
          state: durable,
          ignoredMusicSongs: songs,
          musicImpressions: {
            for (final entry in snapshot.musicImpressions.entries)
              if (!_matchesIgnored(songs, MusicLearningRecording(entry.key)))
                entry.key: entry.value,
          },
          musicReplay: replay,
          revision: snapshot.revision + 1,
          pendingPlayback: snapshot.pendingPlayback
              .where((entry) => !_matchesIgnored(
                  songs,
                  entry.recording ??
                      MusicLearningRecording(entry.candidate['id'] as String)))
              .toList(),
        ),
        token);
    if (!_valid(_music, token)) return false;
    if (rebuild && hadSession) {
      _sessionContexts[_music] = {
        if (anchor != null) 'sessionAnchor': anchor,
      };
    }
    _musicLearningChanged();
    return true;
  }

  bool _matchesIgnored(
          List<IgnoredMusicSong> ignored, MusicLearningRecording? recording) =>
      recording != null &&
      ignored.any((song) =>
          song.recording.matches(recording) ||
          (recording.requested != null &&
              song.recording.matches(recording.requested!)));

  Future<Map<String, dynamic>> _replayMusic(
      Map<String, dynamic> baseline,
      Iterable<MusicLearningStep> steps,
      List<IgnoredMusicSong> ignored,
      int token) async {
    var state = {...baseline};
    for (final step in steps) {
      if (!_valid(_music, token)) return state;
      if (!step.continueSession) state.remove('sessionAnchor');
      if (_matchesIgnored(ignored, step.recording)) continue;
      if (step.event['type'] == 'unblockArtist') {
        final blocks = state['blockedArtists'];
        if (blocks is List) {
          state['blockedArtists'] =
              blocks.where((key) => key != step.event['artistKey']).toList();
        }
        continue;
      }
      final result = await _evaluateLearning(
          _music, const RecommendationSnapshot(), [step.event],
          replayState: state, nowMs: step.nowMs);
      state = {...result.state, ...result.session};
    }
    return state;
  }

  Future<RecommendationSnapshot> _addMusicReplayStep(
      RecommendationSnapshot before,
      RecommendationSnapshot after,
      MusicLearningStep step,
      int token) async {
    final previous = _searchHistoryAllowed
        ? before.musicReplay
        : before.musicReplay?.withoutSearchEvidence();
    final replay = previous != null && previous.steps.isNotEmpty
        ? previous
        : MusicLearningReplay(previous?.earliestMs ?? step.nowMs,
            _nativeState(_music, before), const []);
    var earliest = replay.earliestMs;
    var baseline = replay.baseline;
    final steps = [...replay.steps, step];
    if (steps.length > maximumMusicReplayEntries) {
      final folded = steps.removeAt(0);
      baseline = await _replayMusic(
          baseline, [folded], before.ignoredMusicSongs, token);
      earliest = earliest > steps.first.nowMs ? earliest : steps.first.nowMs;
    }
    final next = after.copyWith(
        musicReplay: MusicLearningReplay(earliest, baseline, steps));
    if (utf8.encode(next.encode()).length <=
        recommendationMaximumBytes - 65536) {
      return next;
    }
    // Preserve the live aggregate if duplicates of a very large baseline
    // would exceed the normal envelope limit. Start the window at the next event.
    return _rebaseMusicReplay(after, step.nowMs);
  }

  RecommendationSnapshot _rebaseMusicReplay(
          RecommendationSnapshot snapshot, int nowMs) =>
      snapshot.copyWith(
          musicReplay: MusicLearningReplay(nowMs, const {}, const []));
}
