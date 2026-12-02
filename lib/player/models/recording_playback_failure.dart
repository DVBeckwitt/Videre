import '../../settings/models/db/server.dart';
import 'backend_playback.dart';
import 'media_event.dart';
import 'playback_recovery.dart';

/// Local playback evidence. Present it only through the sanitized recovery
/// formatters, as provider and decoder errors may contain request data.
class RecordingPlaybackFailure {
  final Object error;
  final Server? instance;
  final RecordingFailureStage stage;
  final PlaybackFailureReason? reason;
  final ({Server primary, Server target})? watchBackup;
  final BackendPlayback? watchRequest;

  const RecordingPlaybackFailure({
    required this.error,
    required this.instance,
    required this.stage,
    this.reason,
    this.watchBackup,
    this.watchRequest,
  });
}
