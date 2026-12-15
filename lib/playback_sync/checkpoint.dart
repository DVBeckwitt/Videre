import 'dart:convert';

enum PlaybackIntent { position, completed, reset }

const maximumProgressTime = 7 * 24 * 60 * 60 * 1000;
const maximumSyncItems = 10000;
final syncIdentifier = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

class PlaybackCheckpoint {
  final int positionMs;
  final int durationMs;
  final PlaybackIntent intent;
  final Map<String, int> revision;

  const PlaybackCheckpoint(
      this.positionMs, this.durationMs, this.intent, this.revision);

  bool matchesDuration(int milliseconds) =>
      intent == PlaybackIntent.reset ||
      (milliseconds > 0 && (durationMs - milliseconds).abs() <= 1000);

  static PlaybackCheckpoint decode(Object? raw) {
    if (raw is! Map ||
        raw['position'] is! int ||
        raw['duration'] is! int ||
        raw['intent'] is! int ||
        raw['revision'] is! Map) {
      throw const FormatException('Invalid playback checkpoint');
    }
    final position = raw['position'] as int;
    final duration = raw['duration'] as int;
    final intent = raw['intent'] as int;
    final revision = raw['revision'] as Map;
    if (position < 0 ||
        position > duration ||
        duration > maximumProgressTime ||
        intent < 0 ||
        intent >= PlaybackIntent.values.length ||
        (duration == 0 && intent != PlaybackIntent.reset.index) ||
        (intent != PlaybackIntent.position.index && position != 0) ||
        revision.isEmpty ||
        revision.length > 100 ||
        revision.entries.any((entry) =>
            entry.key is! String ||
            !syncIdentifier.hasMatch(entry.key as String) ||
            entry.value is! int ||
            (entry.value as int) < 1 ||
            (entry.value as int) >= (1 << 52))) {
      throw const FormatException('Invalid playback checkpoint');
    }
    return PlaybackCheckpoint(position, duration, PlaybackIntent.values[intent],
        Map<String, int>.from(revision));
  }

  Map<String, Object> encode() => {
        'position': positionMs,
        'duration': durationMs,
        'intent': intent.index,
        'revision': revision,
      };

  bool includes(PlaybackCheckpoint other) => other.revision.entries
      .every((entry) => (revision[entry.key] ?? 0) >= entry.value);

  bool samePosition(PlaybackCheckpoint other) =>
      positionMs == other.positionMs &&
      durationMs == other.durationMs &&
      intent == other.intent;

  bool sameRevision(PlaybackCheckpoint other) =>
      includes(other) && other.includes(this);
}

Map<String, int> joinRevisions(Iterable<PlaybackCheckpoint> checkpoints) {
  final result = <String, int>{};
  for (final point in checkpoints) {
    for (final entry in point.revision.entries) {
      if (entry.value > (result[entry.key] ?? 0)) {
        result[entry.key] = entry.value;
      }
    }
  }
  return result;
}

/// Causal ordering preserves an intentional rewind. Independent writes remain
/// alternatives without comparing either playback position or device clocks.
List<PlaybackCheckpoint> mergeCheckpoints(Iterable<PlaybackCheckpoint> current,
    Iterable<PlaybackCheckpoint> incoming) {
  final result = [...current];
  for (final candidate in incoming) {
    final duplicate =
        result.where((point) => point.sameRevision(candidate)).firstOrNull;
    if (duplicate != null && !duplicate.samePosition(candidate)) {
      throw const FormatException('Inconsistent playback revision');
    }
    if (result.any((point) => point.includes(candidate))) continue;
    result.removeWhere(candidate.includes);
    result.add(candidate);
  }
  return result;
}

bool validPlaybackSyncId(String id) =>
    (id.startsWith('watch:') || id.startsWith('podcast:')) &&
    syncIdentifier.hasMatch(id.substring(id.indexOf(':') + 1));

typedef PlaybackDocument = Map<String, List<PlaybackCheckpoint>>;

PlaybackDocument decodePlaybackDocument(List<int> bytes) {
  final json = jsonDecode(utf8.decode(bytes));
  if (json is! Map || json['version'] != 1 || json['items'] is! Map) {
    throw const FormatException('Unsupported playback sync document');
  }
  final items = json['items'] as Map;
  if (items.length > maximumSyncItems) {
    throw const FormatException('Playback sync document is too large');
  }
  final result = <String, List<PlaybackCheckpoint>>{};
  for (final entry in items.entries) {
    final id = entry.key;
    final checkpoints = entry.value;
    if (id is! String ||
        !validPlaybackSyncId(id) ||
        checkpoints is! List ||
        checkpoints.isEmpty ||
        checkpoints.length > 100) {
      throw const FormatException('Invalid playback sync document');
    }
    result[id] =
        mergeCheckpoints([], checkpoints.map(PlaybackCheckpoint.decode));
  }
  return result;
}

List<int> encodePlaybackDocument(PlaybackDocument items) =>
    utf8.encode(jsonEncode({
      'version': 1,
      'items': items.map((key, value) =>
          MapEntry(key, value.map((point) => point.encode()).toList())),
    }));

PlaybackDocument mergePlaybackDocuments(
    PlaybackDocument local, PlaybackDocument remote) {
  final result = {...remote};
  for (final entry in local.entries) {
    result[entry.key] = mergeCheckpoints(result[entry.key] ?? [], entry.value);
  }
  if (result.length > maximumSyncItems) {
    throw const FormatException('Playback sync document is too large');
  }
  return result;
}
