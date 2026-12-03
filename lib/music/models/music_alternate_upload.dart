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

/// Playback metadata was loaded, but it offers no supported audio rendition.
class NoPlayableMusicRendition implements Exception {
  const NoPlayableMusicRendition();
}

/// Classify evidence from the failed upload before searching for another.
/// A bare 404 can be an unsupported endpoint, even on the selected instance.
MusicAlternateUploadStatus classifyMusicAlternateFailure(Object failure) {
  if (failure is NoPlayableMusicRendition) {
    return MusicAlternateUploadStatus.exhausted;
  }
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
    if ((failure.uploadUnavailable || failure.renditionUnplayable) &&
        !failure.backendRetryable) {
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
  final bool confident;
  final Video? original;

  const MusicAlternateUpload(this.upload, {this.confident = false})
      : original = null;

  const MusicAlternateUpload._matched(this.upload, this.original)
      : confident = true;

  Video playbackFor(Video original) => original.copyWith(
        // The decoder uses the upload's connection. Keep the failed
        // recording's own provenance for a later, local-only saved edit.
        playbackSourceId:
            confident ? MusicAlternateUpload._matched(upload, original) : this,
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
