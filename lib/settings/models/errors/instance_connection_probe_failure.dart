import 'dart:async';

import '../../../network/gateway_session_bridge.dart';
import '../../../network/nerdvpn_access.dart';
import 'invidious_service_error.dart';

enum InstanceConnectionProbeStage { stats, videoMetadata }

enum InstanceConnectionProbeResult { reachable, noStreams, incomplete }

class InstanceConnectionProbeCancelled implements Exception {
  const InstanceConnectionProbeCancelled();
}

/// Safe details for display. The upstream body and transport messages may
/// contain credentials or private URLs and must not leave the probe.
class InstanceConnectionProbeFailure implements Exception {
  final InstanceConnectionProbeStage stage;
  final Object? cause;

  InstanceConnectionProbeFailure(this.stage, Object error)
      : cause = switch (error) {
          InvidiousServiceError() => InvidiousServiceError(
              'The instance did not pass the connection check.',
              statusCode: error.statusCode,
              responseWasHtml: error.responseWasHtml,
              retryAfter: error.retryAfter,
              retryAfterIsInvalid: error.retryAfterIsInvalid,
              errorCode: error.isGatewayAccessFailure ? error.errorCode : null,
              isGatewayResponse: error.isGatewayResponse,
            ),
          NerdVpnAccessRequired() => NerdVpnAccessRequired(
              const {
                'waiting',
                'disabled',
                'denied',
                'signInRequired',
                'missing',
                'proxyRequired',
                'rateLimited',
              }.contains(error.state)
                  ? error.state
                  : 'unavailable',
              retryAt: error.retryAt,
            ),
          TimeoutException() => TimeoutException('The request timed out.'),
          GatewayAuthenticationRequired() =>
            const GatewayAuthenticationRequired(),
          _ => null,
        };

  int? get statusCode => switch (cause) {
        InvidiousServiceError(:final statusCode) => statusCode,
        _ => null,
      };
}
