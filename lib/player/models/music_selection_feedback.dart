import '../../settings/models/db/server.dart';
import 'recording_playback_failure.dart';

/// A row's identity in its originating list survives rebuilds and distinguishes
/// repeated recordings. The display title is independent of its identity.
class MusicSelectionOccurrence {
  final Object source;
  final Object id;
  final String title;

  const MusicSelectionOccurrence({
    required this.source,
    required this.id,
    required this.title,
  });

  @override
  bool operator ==(Object other) =>
      other is MusicSelectionOccurrence &&
      source == other.source &&
      id == other.id;

  @override
  int get hashCode => Object.hash(source, id);
}

class MusicSelectionStatus {
  final MusicSelectionOccurrence occurrence;
  final bool failed;
  final RecordingPlaybackFailure? failure;
  final Server? backup;

  const MusicSelectionStatus(this.occurrence,
      {this.failed = false, this.failure, this.backup});
}
