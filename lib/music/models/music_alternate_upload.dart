import 'package:just_audio/just_audio.dart'
    show AndroidMediaFailure, PlayerException;

import '../../network/nerdvpn_access.dart';
import '../../network/origin_scoped_http_client.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../videos/models/music_metadata.dart';
import '../../videos/models/video.dart';
import 'music_artist.dart';

enum MusicAlternateUploadStatus {
  ready,
  choose,
  exhausted,
  instanceUnavailable,
  rateLimited,
  blockedOrigin,
  cancelled,
}

/// The remainder of one ranked page, reserved synchronously before another
/// decoder or a duplicate failure notification can consume the same candidate.
class MusicAlternateUploadCursor {
  Future<MusicAlternateUploadResult> Function(bool Function(), bool)? _next;

  MusicAlternateUploadCursor(
      Future<MusicAlternateUploadResult> Function(bool Function()) next)
      : _next = ((active, _) => next(active));

  MusicAlternateUploadCursor.onFailure(this._next);

  bool get hasNext => _next != null;

  Future<MusicAlternateUploadResult> next(bool Function() isCurrent,
      {bool allowOtherPerformances = true}) {
    final next = _next;
    discard();
    if (next == null || !isCurrent()) {
      return Future.value(const MusicAlternateUploadResult(
          MusicAlternateUploadStatus.cancelled));
    }
    return next(isCurrent, allowOtherPerformances);
  }

  void discard() => _next = null;
}

class MusicAlternateUploadResult {
  final MusicAlternateUploadStatus status;
  final Video? automatic;

  /// Only an equivalent recording can share playback position or a saved match.
  final bool sameRecording;
  final List<Video> choices;
  final Object? failure;
  final MusicAlternateUploadCursor? remainingCandidates;

  const MusicAlternateUploadResult(
    this.status, {
    this.automatic,
    this.sameRecording = true,
    this.choices = const [],
    this.failure,
    this.remainingCandidates,
  });
}

/// Playback metadata was loaded, but it offers no supported audio rendition.
class NoPlayableMusicRendition implements Exception {
  const NoPlayableMusicRendition();
}

/// A classified Android decoder or content error can affect one rendition on
/// this device without establishing that the upload is permanently missing.
bool isTemporaryMusicMediaFailure(Object failure) =>
    failure is PlayerException &&
    (failure.androidMediaFailure ==
            AndroidMediaFailure.invalidProgressiveMedia ||
        failure.androidMediaFailure == AndroidMediaFailure.decoder) &&
    !failure.renditionUnplayable &&
    !failure.uploadUnavailable &&
    !failure.backendRetryable &&
    !failure.mediaOriginBlocked &&
    !failure.nadekoMediaRefused &&
    !failure.hasInstanceCooldown &&
    failure.retryAfter == null;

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
    if ((failure.uploadUnavailable ||
            failure.renditionUnplayable ||
            isTemporaryMusicMediaFailure(failure)) &&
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
    if (failure.isUnavailableMusicRecording) {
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

/// Identity of one verified detail read. Even identical ordinals on different
/// search pages identify different transport snapshots.
class MusicUploadCandidate {
  final int ordinal;
  MusicUploadCandidate(this.ordinal);
}

/// Ephemeral transport identity. Queue/library actions continue to refer to
/// the original occurrence, while the decoder and timed data use [upload].
class MusicAlternateUpload {
  final Video upload;
  final bool confident;
  final bool sameRecording;
  final bool userSelected;
  final bool allowSavingMatch;
  final Video? original;
  final MusicAlternateUploadCursor? remainingCandidates;

  int? get candidateOrdinal => switch (upload.playbackSourceId) {
        MusicUploadCandidate(:final ordinal) => ordinal,
        _ => null,
      };

  bool get hasRemainingCandidates => remainingCandidates?.hasNext == true;

  const MusicAlternateUpload(this.upload,
      {this.confident = false,
      this.sameRecording = true,
      this.userSelected = false,
      this.allowSavingMatch = true,
      this.remainingCandidates})
      : original = null;

  const MusicAlternateUpload._matched(
      this.upload,
      this.original,
      this.remainingCandidates,
      this.userSelected,
      this.allowSavingMatch,
      this.sameRecording)
      : confident = true;

  Video playbackFor(Video original) => original.copyWith(
        // The decoder uses the upload's connection. Keep the failed
        // recording's own provenance for a later, local-only saved edit.
        playbackSourceId: confident
            ? MusicAlternateUpload._matched(
                upload,
                original,
                remainingCandidates,
                userSelected,
                allowSavingMatch,
                sameRecording)
            : this,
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

extension MusicVersionPresentation on Video {
  /// The recording to credit in Now Playing. Queue and library actions still
  /// belong to the requested song.
  Video get soundingMusicVersion {
    final source = playbackSourceId;
    if (source is! MusicAlternateUpload || source.sameRecording) return this;
    final upload = source.upload;
    if (upload.musicMetadata != null) return upload;
    final credits = upload.stockArtTrackCredits;
    final author = MusicArtistCredit.forAuthor(
        upload.author, upload.authorId, upload.authorUrl);
    return upload.copyWith(
        musicMetadata: MusicMetadata(
      title: upload.title ?? '',
      artist: credits.isEmpty
          ? upload.author?.trim() ?? ''
          : credits.artistNames.join(', '),
      artistCredits:
          credits.isNotEmpty ? credits : [if (author != null) author],
      album: upload.stockArtTrackAlbum,
    ));
  }
}
