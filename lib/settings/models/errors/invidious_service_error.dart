import '../../../network/nerdvpn_origin.dart';

class InvidiousServiceError extends Error {
  final String message;
  final int? statusCode;
  final bool responseWasHtml;
  final Duration? retryAfter;
  final bool retryAfterIsInvalid;
  final String? errorCode;
  final bool isGatewayResponse;

  InvidiousServiceError(
    this.message, {
    this.statusCode,
    this.responseWasHtml = false,
    this.retryAfter,
    this.retryAfterIsInvalid = false,
    this.errorCode,
    this.isGatewayResponse = false,
  });

  bool get isRateLimited => statusCode == 429;

  bool get _canIdentifyRecordingFailure =>
      !responseWasHtml &&
      !isGatewayAccessFailure &&
      !retryAfterIsInvalid &&
      retryAfter == null;

  /// A bare 404 can also mean that the endpoint is missing.
  bool get isUnavailableRecording =>
      (statusCode == 404 || statusCode == 410) &&
      errorCode == 'Video unavailable' &&
      _canIdentifyRecordingFailure;

  /// Some instances return the upstream player's missing-upload message as
  /// HTTP 500. Match only the exact JSON error, never the display message.
  bool get isUnavailableMusicRecording =>
      isUnavailableRecording ||
      (statusCode == 500 &&
          errorCode == 'This video is unavailable' &&
          !isGatewayResponse &&
          _canIdentifyRecordingFailure);

  bool get blocksFurtherFeedRequests =>
      isGatewayAccessFailure ||
      statusCode == 401 ||
      statusCode == 403 ||
      isRateLimited ||
      errorCode == 'Invalid scope' ||
      message == 'Invalid scope' ||
      retryAfterIsInvalid ||
      (retryAfter ?? Duration.zero) > Duration.zero;

  bool get allowsAlternateFeedEndpoint =>
      const {404, 405, 410, 500, 501, 502, 503, 504}.contains(statusCode) &&
      !blocksFurtherFeedRequests;

  // Keep Retry-After for the message, but do not gate a fresh NerdVPN request.
  Duration? localRetryAfterFor(String? serverUrl) => isRateLimited &&
          (isGatewayResponse || (serverUrl != null && isNerdVpnUrl(serverUrl)))
      ? null
      : retryAfter;

  bool get isGatewayAccessFailure =>
      isGatewayResponse &&
      const {
        'credentials_required',
        'invalid_credentials',
        'not_yet_eligible',
        'access_disabled',
        'access_denied',
        'rate_limited',
        'unavailable',
      }.contains(errorCode);

  bool get isAuthenticationFailure =>
      !responseWasHtml &&
      !isGatewayAccessFailure &&
      errorCode != 'Invalid scope' &&
      (statusCode == 401 || statusCode == 403);

  @override
  String toString() => message;
}

/// An instance returned successful HTTP with its private-video placeholder.
class PrivateRecordingPlaceholder extends InvidiousServiceError {
  PrivateRecordingPlaceholder(int httpStatus)
      : super('The instance returned a private recording placeholder.',
            statusCode: httpStatus);
}

/// A recently received Retry-After still applies. No new HTTP request was sent.
class RecordingRetryCooldown extends InvidiousServiceError {
  RecordingRetryCooldown(Duration remaining)
      : super(
            'Too many requests. Try again in '
            '${(remaining.inMilliseconds / 1000).ceil()} seconds.',
            retryAfter: remaining);

  @override
  bool get isRateLimited => true;
}
