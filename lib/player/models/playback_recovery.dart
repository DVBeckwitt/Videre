import '../../settings/models/errors/invidious_service_error.dart';
import 'backend_playback.dart';

/// Invidious also returns 404 for missing endpoints. Only its structured
/// recording-specific response establishes that this upload is unavailable.
bool isUnavailableMusicVideo(Object error) =>
    error is InvidiousServiceError &&
    (error.statusCode == 404 || error.statusCode == 410) &&
    error.errorCode == 'Video unavailable' &&
    !error.responseWasHtml &&
    !error.isGatewayAccessFailure &&
    !error.retryAfterIsInvalid &&
    error.retryAfter == null;

/// Shared by every decoder for one queue occurrence, including mode changes.
class PlaybackRecoveryBudget {
  int _attempts = 0;

  bool get hasRemaining => _attempts < 2;

  Duration? reserve() {
    if (!hasRemaining) return null;
    return Duration(seconds: _attempts++ == 0 ? 1 : 3);
  }
}

bool isPlaybackRefreshRetryable(Object error, {required bool hasAlternate}) {
  if (hasAlternate &&
      error is InvidiousServiceError &&
      isUnavailableBackend(error)) {
    return false;
  }
  return isBackendRetryable(error) ||
      (error is InvidiousServiceError &&
          !error.isGatewayAccessFailure &&
          !error.responseWasHtml &&
          !error.retryAfterIsInvalid &&
          (error.retryAfter ?? Duration.zero) <= Duration.zero &&
          const {408, 500}.contains(error.statusCode));
}
