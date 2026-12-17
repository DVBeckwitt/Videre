import '../../music/models/music_alternate_upload.dart';
import '../../network/gateway_session_bridge.dart';
import '../../network/nerdvpn_access.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import 'backend_playback.dart';
import 'media_event.dart';
import 'playback_recovery.dart';

/// Local playback evidence. Present it only through the sanitized recovery
/// formatters, as provider and decoder errors may contain request data.
class RecordingPlaybackFailure {
  final Object? error;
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

  bool get showsNadekoAdvice {
    if (!isNadekoPlaybackOrigin(instance) ||
        (reason != null &&
            reason != PlaybackFailureReason.instanceUnavailable &&
            reason != PlaybackFailureReason.temporaryStreamFailure)) {
      return false;
    }
    final cause = error;
    if (recordingRequiresSignIn(cause, stage) ||
        isPrivateRecordingPlaceholder(cause)) {
      return false;
    }
    // Watch also uses this advice. Music-only upload failures are already
    // identified by the playback reason above.
    if (cause is InvidiousServiceError) {
      return !cause.isGatewayAccessFailure &&
          cause.statusCode != 401 &&
          !cause.isRateLimited &&
          !cause.retryAfterIsInvalid &&
          cause.retryAfter == null &&
          !cause.isUnavailableRecording;
    }
    return cause is! NerdVpnAccessRequired &&
        cause is! GatewayTransportUnavailable &&
        (cause == null ||
            classifyMusicAlternateFailure(cause) ==
                MusicAlternateUploadStatus.instanceUnavailable);
  }

  bool get offersNadekoInstanceChoice =>
      showsNadekoAdvice || reason == PlaybackFailureReason.nadekoMediaRefused;
}
