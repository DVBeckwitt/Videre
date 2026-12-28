import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart' show PlayerException;

import '../../l10n/generated/app_localizations.dart';
import '../../music/models/music_alternate_upload.dart';
import '../../music/services/cached_music.dart';
import '../../network/gateway_session_bridge.dart';
import '../../network/nerdvpn_access.dart';
import '../../network/origin_scoped_http_client.dart'
    show InstanceRedirectRefused;
import '../../settings/models/db/server.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../videos/models/video.dart';
import 'backend_playback.dart';
import 'local_music_playback.dart';
import 'media_event.dart';
import 'music_startup_budget.dart';

bool isUnavailableMusicVideo(Object error) =>
    error is InvidiousServiceError && error.isUnavailableMusicRecording;

bool isPrivateRecordingPlaceholder(Object? error) =>
    error is PrivateRecordingPlaceholder;

bool isUnexplainedRecordingNotFound(Object error) =>
    error is InvidiousServiceError &&
    error.statusCode == 404 &&
    !isUnavailableMusicVideo(error) &&
    !error.isGatewayAccessFailure &&
    !error.retryAfterIsInvalid &&
    error.retryAfter == null;

/// A bare 404 can justify a user-initiated retry of a separately verified public
/// recording. Unknown structured errors could indicate an access restriction.
bool canOfferRecordingBackupFor(Object error) =>
    isUnexplainedRecordingNotFound(error) &&
    error is InvidiousServiceError &&
    (error.responseWasHtml ||
        const {null, '', 'not found', '404', '404 not found'}
            .contains(error.errorCode?.trim().toLowerCase()));

bool hasWatchStreams(Video source, {required bool audio}) =>
    source.formatStreams?.any((stream) => !stream.isLegacyHd720) == true ||
    (!audio || !kIsWeb && defaultTargetPlatform == TargetPlatform.android) &&
        (source.dashUrl?.trim().isNotEmpty == true ||
            source.hlsUrl?.trim().isNotEmpty == true) ||
    audio &&
        source.adaptiveFormats?.any((format) =>
                format.type.trim().toLowerCase().startsWith('audio/')) ==
            true;

bool isKnownPublicRecording(Video video) =>
    video.canRoutePublicly &&
    !isLocalMusicPlaybackId(video.videoId) &&
    video.explicitMusicDownload == null &&
    !video.downloadPlaybackOnly;

bool isNadekoPlaybackOrigin(Server? server) {
  final uri = Uri.tryParse(server?.url ?? '');
  return uri != null &&
      uri.scheme == 'https' &&
      uri.host == 'inv.nadeko.net' &&
      uri.port == 443 &&
      uri.userInfo.isEmpty;
}

bool isNadekoAudioRefusal(Object error, Server? server) =>
    error is PlayerException &&
    error.nadekoMediaRefused &&
    isNadekoPlaybackOrigin(server);

/// Native upload unavailability identifies the same opened remote progressive
/// source and excludes missing manifest children or access failures.
bool isMissingMusicPlaybackSource(Object error) =>
    error is NoPlayableMusicRendition ||
    error is PlayerException &&
        error.uploadUnavailable &&
        !error.renditionUnplayable &&
        !error.backendRetryable &&
        !error.mediaOriginBlocked &&
        !error.hasInstanceCooldown;

/// A refused or interrupted stream from a recent metadata handoff can
/// become playable after a fresh lookup of the same ID on the same route.
/// The refresh creates a new source token, so this path cannot repeat.
bool shouldRefreshPreparedMusic(Video failed, Object cause) {
  final route = failed.playbackConnection ?? failed.backendPlayback;
  return failed.playbackSourceId is PreparedMusicSource &&
      isKnownPublicRecording(failed) &&
      failed.musicMetadata != null &&
      route != null &&
      !route.isInstanceFallback &&
      !route.manualSelection &&
      route.activityRoute?.isPlaybackChoice != true &&
      cause is PlayerException &&
      !cause.hasInstanceCooldown &&
      cause.retryAfter == null &&
      !cause.mediaOriginBlocked &&
      !cause.nadekoMediaRefused &&
      !cause.renditionUnplayable &&
      (cause.backendRetryable || cause.uploadUnavailable);
}

bool _canRecoverMissingMusicRendition(Video? video, Object error) {
  if (!isMissingMusicPlaybackSource(error) ||
      video == null ||
      video.musicMetadata == null ||
      video.playbackSourceId is MusicAlternateUpload ||
      CachedMusicPlayback.of(video) != null ||
      !isKnownPublicRecording(video)) {
    return false;
  }
  final route = video.playbackConnection ?? video.backendPlayback;
  return route?.manualSelection != true &&
      video.backendPlayback?.manualSelection != true &&
      route?.activityRoute?.isPlaybackChoice != true;
}

bool canTryBackendForMissingRendition(Video? video, Object error) =>
    _canRecoverMissingMusicRendition(video, error) &&
    video?.backendPlayback?.canRetry == true;

bool canTryBackupForMissingRendition(Video? video, Object error) =>
    _canRecoverMissingMusicRendition(video, error) &&
    (video?.playbackConnection ?? video?.backendPlayback)
            ?.activityRoute
            ?.hasBackups ==
        true;

/// Shared by the backend and instance attempts to play one missing source.
class MissingMusicPlaybackRecovery {
  bool hasUnconfirmedRoute = false;
}

enum RecordingFailureStage { metadata, audio, video }

String playbackInstanceLabel(AppLocalizations l10n, Server? instance) {
  final name = instance?.name.trim();
  return name == null || name.isEmpty ? l10n.playbackUnnamedInstance : name;
}

String recordingBackupActionLabel(AppLocalizations l10n, Server instance) {
  final name = instance.name.trim();
  return name.isEmpty ? l10n.playbackTryBackup : l10n.playbackTryOn(name);
}

bool recordingRequiresSignIn(Object? error, RecordingFailureStage stage) {
  if (error is GatewayAuthenticationRequired) return true;
  if (error is NerdVpnAccessRequired) {
    return const {'signInRequired', 'missing'}.contains(error.state);
  }
  if (error is! InvidiousServiceError) return false;
  final code = error.errorCode?.trim().toLowerCase();
  if (error.isGatewayAccessFailure) {
    return const {'credentials_required', 'invalid_credentials'}.contains(code);
  }
  return stage == RecordingFailureStage.metadata &&
      error.isAuthenticationFailure &&
      (error.statusCode == 401 ||
          const {'invalid token', 'unauthorized', 'sign in required'}
              .contains(code));
}

String getRecordingFailureMessage(AppLocalizations l10n, Object? error,
    {required String instance, required RecordingFailureStage stage}) {
  if (error is NerdVpnAccessRequired || error is GatewayTransportUnavailable) {
    return error.toString();
  }
  if (recordingRequiresSignIn(error, stage)) {
    return l10n.playbackRecordingSignIn(instance);
  }
  if (error is InvidiousServiceError) {
    if (error.isRateLimited || error.isGatewayAccessFailure) {
      return error.message;
    }
  }
  if (isPrivateRecordingPlaceholder(error)) {
    return l10n.playbackPrivateRecording(instance);
  }
  return switch (stage) {
    RecordingFailureStage.metadata =>
      l10n.playbackRecordingLoadFailed(instance),
    RecordingFailureStage.audio => l10n.playbackAudioStartFailed(instance),
    RecordingFailureStage.video => l10n.playbackVideoStartFailed(instance),
  };
}

String recordingFailureDetails(
    AppLocalizations l10n, Object? error, RecordingFailureStage stage) {
  final operation = switch (stage) {
    RecordingFailureStage.metadata => l10n.playbackFailureMetadata,
    RecordingFailureStage.audio => l10n.playbackFailureAudio,
    RecordingFailureStage.video => l10n.playbackFailureVideo,
  };
  final status = switch (error) {
    InvidiousServiceError(:final statusCode) => statusCode,
    PlayerException(:final manifestHttpStatus) => manifestHttpStatus,
    PlaybackFailureReason.nadekoMediaRefused => 403,
    _ => null,
  };
  return [
    operation,
    if (status != null) l10n.playbackFailureHttpStatus(status),
    if (error is RecordingRetryCooldown)
      error.message
    else if (isPrivateRecordingPlaceholder(error))
      l10n.playbackFailurePrivatePlaceholder
    else if (error is InvidiousServiceError && error.responseWasHtml)
      l10n.playbackFailureHtmlResponse
    else if (error is InvidiousServiceError && error.isUnavailableRecording)
      l10n.playbackFailureUnavailableResponse,
  ].join('\n');
}

/// Shared by every decoder for one queue occurrence, including mode changes.
class PlaybackRecoveryBudget {
  int _attempts = 0;

  bool get hasRemaining => _attempts < 2;

  Duration? reserve() {
    if (!hasRemaining) return null;
    return Duration(seconds: _attempts++ == 0 ? 1 : 3);
  }
}

/// Metadata refresh and instance fallback both treat transport errors and
/// ordinary request timeouts and server failures as recoverable.
bool isPlaybackMetadataRetryable(Object error) =>
    isBackendRetryable(error) ||
    error is InstanceRedirectRefused && error.videoEndpointUnavailable ||
    (error is InvidiousServiceError &&
        !error.isGatewayAccessFailure &&
        !error.responseWasHtml &&
        !error.retryAfterIsInvalid &&
        (error.retryAfter ?? Duration.zero) <= Duration.zero &&
        const {408, 500}.contains(error.statusCode));

bool isPlaybackRefreshRetryable(Object error, {required bool hasAlternate}) =>
    error is! InstanceRedirectRefused &&
    !(hasAlternate &&
        error is InvidiousServiceError &&
        isUnavailableBackend(error)) &&
    isPlaybackMetadataRetryable(error);
