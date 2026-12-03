import 'package:flutter/widgets.dart' show Route;

import '../../settings/models/db/server.dart';
import '../../videos/models/ided_video.dart';
import 'recording_playback_failure.dart';

/// A row's identity in its originating list survives rebuilds and distinguishes
/// repeated recordings. The display title is independent of its identity.
class MusicSelectionOccurrence {
  final Object source;
  final Object id;
  final String title;
  final IdedVideo? entry;

  const MusicSelectionOccurrence({
    required this.source,
    required this.id,
    required this.title,
    this.entry,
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
  final bool showOpeningPlayer;
  final Route<dynamic>? openingRoute;
  final RecordingPlaybackFailure? failure;
  final Server? backup;

  const MusicSelectionStatus(this.occurrence,
      {this.failed = false,
      this.showOpeningPlayer = false,
      this.openingRoute,
      this.failure,
      this.backup});
}
