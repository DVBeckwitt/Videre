import 'package:just_audio/just_audio.dart' show PlayerException;

import '../../network/nerdvpn_access.dart';
import '../../network/origin_scoped_http_client.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../videos/models/video.dart';

enum MusicAlternateUploadStatus {
  ready,
  choose,
  exhausted,
  instanceUnavailable,
  rateLimited,
  blockedOrigin,
  cancelled,
}

class MusicAlternateUploadResult {
  final MusicAlternateUploadStatus status;
  final Video? automatic;
  final List<Video> choices;
  final Object? failure;

  const MusicAlternateUploadResult(
    this.status, {
    this.automatic,
    this.choices = const [],
    this.failure,
  });
}

/// Classify evidence from the failed upload before searching for another.
/// A bare 404 can be an unsupported endpoint, even on the selected instance.
MusicAlternateUploadStatus classifyMusicAlternateFailure(Object failure) {
  if (failure is NerdVpnAccessRequired && failure.state == 'rateLimited') {
    return MusicAlternateUploadStatus.rateLimited;
  }
  if (failure is InstanceRedirectRefused) {
    return MusicAlternateUploadStatus.blockedOrigin;
  }
  if (failure is PlayerException) {
    if (failure.hasInstanceCooldown) {
      return MusicAlternateUploadStatus.rateLimited;
    }
    if (failure.mediaOriginBlocked) {
      return MusicAlternateUploadStatus.blockedOrigin;
    }
    if (failure.uploadUnavailable && !failure.backendRetryable) {
      return MusicAlternateUploadStatus.exhausted;
    }
  }
  if (failure is InvidiousServiceError) {
    if (failure.isRateLimited ||
        failure.retryAfterIsInvalid ||
        failure.retryAfter != null) {
      return MusicAlternateUploadStatus.rateLimited;
    }
    if (!failure.responseWasHtml &&
        !failure.isGatewayAccessFailure &&
        const {404, 410}.contains(failure.statusCode) &&
        failure.errorCode == 'Video unavailable') {
      return MusicAlternateUploadStatus.exhausted;
    }
  }
  return MusicAlternateUploadStatus.instanceUnavailable;
}

/// Identifies the recording used for playback positions and timed segments.
String musicTimelineId(Video video) => switch (video.playbackSourceId) {
      MusicAlternateUpload(:final upload) => upload.videoId,
      _ => video.videoId,
    };

/// Ephemeral transport identity. Queue/library actions continue to refer to
/// the original occurrence, while the decoder and timed data use [upload].
class MusicAlternateUpload {
  final Video upload;

  const MusicAlternateUpload(this.upload);

  Video playbackFor(Video original) => original.copyWith(
        playbackSourceId: this,
        lengthSeconds: upload.lengthSeconds,
        adaptiveFormats: upload.adaptiveFormats,
        formatStreams: null,
        hlsUrl: null,
        dashUrl: null,
        captions: const [],
        chapters: upload.chapters,
        storyboards: const [],
        playbackConnection: upload.playbackConnection,
        backendPlayback: upload.backendPlayback,
      );
}
