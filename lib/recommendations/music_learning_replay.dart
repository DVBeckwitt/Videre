import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:unorm_dart/unorm_dart.dart' as unicode;

import '../content_filter/community_models.dart';
import '../videos/models/video.dart';
import 'playback_checkpoint.dart';
import 'recommendation_snapshot.dart';

const maximumMusicReplayEntries = 96;
const maximumIgnoredSongs = 500;
final _videoId = RegExp(r'^[A-Za-z0-9_-]{11}$');
final _hash = RegExp(r'^[0-9a-f]{64}$');
final _localId = RegExp(r'^device:(?:playlist:)?[0-9a-f]{64}$');
final _address =
    RegExp(r'(?:[A-Za-z][A-Za-z0-9+.-]*://|www\.)\S+', caseSensitive: false);

String _label(String text) =>
    unicode.nfc(text.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase());

String _display(String text) =>
    String.fromCharCodes(text.replaceAll(_address, '').trim().runes.take(200));

bool _validId(String id) => _videoId.hasMatch(id) || _localId.hasMatch(id);

/// An upload ID is always sufficient. Across IDs, require a verified automatic
/// replacement or distributor metadata tied to the same release and edition.
class MusicLearningRecording {
  final String id;
  final String? originalId;
  final String? releaseTrack;
  final int? seconds;

  /// The requested queue song when this particular listen used a different
  /// performance. Used only for this listen's exclusion and replay.
  final MusicLearningRecording? requested;

  const MusicLearningRecording(this.id,
      {this.originalId, this.releaseTrack, this.seconds, this.requested});

  factory MusicLearningRecording.of(Video video, {Video? requested}) {
    final music = video.musicMetadata;
    final version = music?.versionOrigin;
    final account = video.watchSource;
    final verifiedOrigin = version != null &&
        (version.publiclyListed ||
            account != null && version.admitsAccount(account));
    final originalId = verifiedOrigin ? version.originalId : null;
    final album = music?.albumPlaylistId;
    final duration = video.lengthSeconds;
    final title = _label(music?.title ?? '');
    final artist = _label(music?.artist ?? '');
    // Keep all edition markers in the title. A manually selected alternate
    // can carry the saved recording's labels, so never match it by release.
    final releaseTrack = album != null &&
            music?.isArtTrack == true &&
            (verifiedOrigin ||
                version == null &&
                    normalizeChannelId(video.authorId) != null) &&
            title.isNotEmpty &&
            artist.isNotEmpty &&
            duration != null &&
            duration > 0 &&
            duration <= 604800
        ? sha256
            .convert(utf8.encode(jsonEncode([album, title, artist])))
            .toString()
        : null;
    return MusicLearningRecording(video.videoId,
        originalId: originalId,
        releaseTrack: releaseTrack,
        seconds: releaseTrack == null ? null : duration,
        requested: requested != null && requested.videoId != video.videoId
            ? MusicLearningRecording.of(requested)
            : null);
  }

  bool matches(MusicLearningRecording other) =>
      id == other.id ||
      id == other.originalId ||
      originalId == other.id ||
      (originalId != null && originalId == other.originalId) ||
      (releaseTrack != null &&
          releaseTrack == other.releaseTrack &&
          (seconds! - other.seconds!).abs() <= 3);

  Object toJson() => [
        id,
        originalId,
        releaseTrack,
        seconds,
        if (requested != null) requested!.toJson()
      ];

  static MusicLearningRecording? tryParse(Object? value) {
    if (value
        case [
          final String id,
          final String? origin,
          final String? release,
          final int? seconds,
          ...final originSong
        ]
        when _validId(id) &&
            (origin == null || _videoId.hasMatch(origin)) &&
            originSong.length <= 1 &&
            (release == null && seconds == null ||
                release != null &&
                    _hash.hasMatch(release) &&
                    seconds != null &&
                    seconds > 0 &&
                    seconds <= 604800)) {
      MusicLearningRecording? requested;
      if (originSong.isNotEmpty) {
        final raw = originSong.single;
        if (raw is! List || raw.length != 4) return null;
        requested = tryParse(raw);
        if (requested == null ||
            !_videoId.hasMatch(id) ||
            !_videoId.hasMatch(requested.id) ||
            requested.id == id) {
          return null;
        }
      }
      return MusicLearningRecording(id,
          originalId: origin,
          releaseTrack: release,
          seconds: seconds,
          requested: requested);
    }
    return null;
  }
}

class IgnoredMusicSong {
  final MusicLearningRecording recording;
  final String title;
  final String artist;
  final int revision;

  const IgnoredMusicSong(
      this.recording, this.title, this.artist, this.revision);

  factory IgnoredMusicSong.of(Video video, int revision) => IgnoredMusicSong(
      MusicLearningRecording.of(video),
      _display(video.musicMetadata?.title ?? video.title ?? ''),
      _display(video.musicMetadata?.artist ?? video.author ?? ''),
      revision);

  Object toJson() => [recording.toJson(), title, artist, revision];

  static IgnoredMusicSong? tryParse(Object? value) {
    if (value
        case [
          final Object recording,
          final String title,
          final String artist,
          final int revision
        ]
        when title == _display(title) &&
            artist == _display(artist) &&
            revision >= 0 &&
            revision <= 9007199254740991) {
      final identity = MusicLearningRecording.tryParse(recording);
      if (identity != null && identity.requested == null) {
        return IgnoredMusicSong(identity, title, artist, revision);
      }
    }
    return null;
  }
}

/// Each row retains the original evaluation boundary. The native engine runs
/// time-based decay and session expiry at that boundary even if the event was
/// too short to contribute. List order is the committed event sequence.
class MusicLearningStep {
  final int nowMs;
  final bool continueSession;
  final Map<String, Object?> event;
  final MusicLearningRecording? recording;
  final String? playlistKey;

  const MusicLearningStep(this.nowMs, this.continueSession, this.event,
      {this.recording, this.playlistKey});

  Object toJson() =>
      [nowMs, continueSession, event, recording?.toJson(), playlistKey];

  static MusicLearningStep? tryParse(Object? value) {
    if (value
        case [
          final int nowMs,
          final bool carry,
          final Map raw,
          final Object? identity,
          final String? playlist
        ]
        when nowMs >= 0 &&
            nowMs <= PlaybackCheckpoint.maxTimestamp &&
            (playlist == null || _hash.hasMatch(playlist))) {
      final recording = MusicLearningRecording.tryParse(identity);
      if (identity != null && recording == null) return null;
      if (!_validEvent(raw)) return null;
      if (recording != null &&
          (raw['type'] == 'genreListen'
              ? !_localId.hasMatch(recording.id)
              : !const {'listen', 'skip'}.contains(raw['type']) ||
                  (raw['candidate'] as Map?)?['id'] != recording.id)) {
        return null;
      }
      return MusicLearningStep(nowMs, carry, Map<String, Object?>.from(raw),
          recording: recording, playlistKey: playlist);
    }
    return null;
  }

  static bool _validEvent(Map event) {
    if (event['type'] == 'unblockArtist') {
      return event.length == 2 && _safeText(event['artistKey'], 512);
    }
    final id = event['id'];
    final at = event['timeMs'];
    if (id is! String ||
        !RegExp(r'^[a-zA-Z0-9:_-]{1,200}$').hasMatch(id) ||
        at is! int ||
        at < 0 ||
        at > PlaybackCheckpoint.maxTimestamp) {
      return false;
    }
    if (!const {
      'listen',
      'skip',
      'like',
      'dislike',
      'notInterested',
      'block',
      'unblock',
      'save',
      'playlistAdd',
      'genreListen',
      'search'
    }.contains(event['type'])) {
      return false;
    }
    return event.entries.every((item) => switch (item.key) {
          'id' || 'type' || 'timeMs' => true,
          'candidate' => _validCandidate(item.value),
          'playedMs' || 'durationMs' => item.value is int &&
              (item.value as int) >= 0 &&
              (item.value as int) <= PlaybackCheckpoint.maxPlayedMs,
          'skipped' || 'completed' || 'intentional' => item.value is bool,
          'source' => item.value == 'selected' || item.value == 'autoplay',
          'genre' => _safeText(item.value, 80),
          'queryHash' =>
            item.value is String && _hash.hasMatch(item.value as String),
          _ => false,
        });
  }

  static bool _validCandidate(Object? candidate) =>
      candidate is Map &&
      candidate['id'] is String &&
      _videoId.hasMatch(candidate['id'] as String) &&
      candidate.entries.every((item) => switch (item.key) {
            'id' => true,
            'title' => _safeText(item.value, 1000),
            'author' || 'artist' => _safeText(item.value, 300),
            'authorId' => _safeText(item.value, 128),
            'artistKey' => _safeText(item.value, 512),
            'creditedArtist' => item.value == true,
            'genre' ||
            'category' =>
              item.value == null || _safeText(item.value, 100),
            'durationSeconds' => item.value == null ||
                item.value is int &&
                    (item.value as int) >= 0 &&
                    (item.value as int) <= 604800,
            'isLive' || 'isShort' => item.value is bool,
            _ => false,
          });

  static bool _safeText(Object? value, int max) =>
      value is String && value.runes.length <= max && !_address.hasMatch(value);
}

/// Older aggregate state remains in the baseline and cannot be decomposed.
class MusicLearningReplay {
  final int earliestMs;
  final Map<String, dynamic> baseline;
  final List<MusicLearningStep> steps;

  const MusicLearningReplay(this.earliestMs, this.baseline, this.steps);

  MusicLearningReplay withoutSearchEvidence() => MusicLearningReplay(
        earliestMs,
        {...baseline}..remove(musicSearchEvidenceField),
        [
          for (final step in steps)
            if (step.event.containsKey('queryHash'))
              MusicLearningStep(step.nowMs, step.continueSession,
                  {...step.event}..remove('queryHash'))
            else
              step,
        ],
      );

  Object toJson() => {
        'version': 1,
        'earliestMs': earliestMs,
        'baseline': baseline,
        'steps': steps.map((step) => step.toJson()).toList(),
      };

  static MusicLearningReplay? tryParse(Object? value) {
    if (value is! Map || value.length != 4 || value['version'] != 1) {
      return null;
    }
    final earliest = value['earliestMs'];
    final baseline = value['baseline'];
    final rawSteps = value['steps'];
    if (earliest is! int ||
        earliest < 0 ||
        earliest > PlaybackCheckpoint.maxTimestamp ||
        baseline is! Map<String, dynamic> ||
        !validNativeSnapshot(baseline) ||
        (baseline.isNotEmpty && baseline['domain'] != 'music') ||
        rawSteps is! List ||
        rawSteps.length > maximumMusicReplayEntries) {
      return null;
    }
    final steps = <MusicLearningStep>[];
    for (final raw in rawSteps) {
      final step = MusicLearningStep.tryParse(raw);
      if (step == null) return null;
      steps.add(step);
    }
    return MusicLearningReplay(earliest, baseline, steps);
  }
}
