import 'dart:async';

import '../../../l10n/generated/app_localizations.dart';
import '../../../network/gateway_session_bridge.dart';
import '../../../network/nerdvpn_access.dart';
import '../../models/errors/instance_connection_probe_failure.dart';
import '../../models/errors/invidious_service_error.dart';

String instanceConnectionProbeMessage(
    AppLocalizations locals, InstanceConnectionProbeFailure failure) {
  final stats = failure.stage == InstanceConnectionProbeStage.stats;
  final status = failure.statusCode;
  return [
    stats
        ? locals.instanceProbeStatsFailed
        : locals.instanceProbeMetadataFailed,
    if (status != null) locals.playbackFailureHttpStatus(status),
    instanceConnectionAdvice(locals, failure.cause, stats: stats),
  ].join('\n');
}

/// Localized guidance without probe status or raw server response text.
String instanceConnectionAdvice(AppLocalizations locals, Object? cause,
    {bool stats = false}) {
  return switch (cause) {
    InvidiousServiceError error => _responseAdvice(locals, error, stats: stats),
    NerdVpnAccessRequired(:final state) => switch (state) {
        'waiting' => locals.nerdVpnAccessPendingShort,
        'disabled' => locals.nerdVpnAccessDisabled,
        'denied' => locals.nerdVpnAccessDenied,
        'proxyRequired' => locals.nerdVpnProxyRequired,
        'rateLimited' => locals.instanceRateLimitedHelp,
        'missing' || 'signInRequired' => locals.instanceUnauthorizedHelp,
        _ => locals.nerdVpnAccessUnavailable,
      },
    GatewayAuthenticationRequired() => locals.instanceUnauthorizedHelp,
    TimeoutException() => locals.instanceTimeoutHelp,
    _ => locals.instanceConnectionHelp,
  };
}

String _responseAdvice(AppLocalizations locals, InvidiousServiceError error,
    {required bool stats}) {
  if (error.isRateLimited) {
    final delay = error.retryAfter;
    return delay != null && delay > Duration.zero
        ? locals.instanceRetryAfterHelp((delay.inMilliseconds / 1000).ceil())
        : locals.instanceRateLimitedHelp;
  }
  if (error.isGatewayAccessFailure) {
    switch (error.errorCode) {
      case 'credentials_required' || 'invalid_credentials':
        return locals.instanceProbeNerdVpnKeyRejected;
      case 'not_yet_eligible':
        return locals.nerdVpnAccessPendingShort;
      case 'access_disabled':
        return locals.nerdVpnAccessDisabled;
      case 'access_denied':
        return locals.nerdVpnAccessDenied;
      case 'unavailable':
        return locals.nerdVpnAccessUnavailable;
    }
  }
  if (error.statusCode == 401) return locals.instanceUnauthorizedHelp;
  if (error.responseWasHtml) {
    return stats
        ? locals.instanceProbeStatsHtml
        : locals.instanceBrowserChallengeHelp;
  }
  if (error.statusCode == 403) return locals.instanceForbiddenHelp;
  return switch (error.statusCode ?? 0) {
    >= 200 && < 300 => stats
        ? locals.instanceProbeInvalidStats
        : locals.instanceInvalidResponseHelp,
    >= 300 && < 400 => locals.instanceProbeRedirect,
    >= 500 => locals.instanceProbeServerError,
    _ => locals.instanceConnectionHelp,
  };
}
