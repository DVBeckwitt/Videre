import '../../videos/models/ided_video.dart';
import 'backend_playback.dart';
import 'media_event.dart';
import 'music_audio_quality.dart';

/// Native opening exhausted the admitted renditions for this selection.
class ManualMusicSourceFailure implements Exception {
  final Object cause;
  final bool canTryInstanceFallback;
  final bool refreshStalledOpening;
  final bool refreshNetworkHandoff;
  final PlaybackFailureReason? reason;
  final ({
    BackendPlayback route,
    MusicStreamingQuality quality
  })? failedRemoteSource;

  const ManualMusicSourceFailure(this.cause,
      {this.canTryInstanceFallback = false,
      this.refreshStalledOpening = false,
      this.refreshNetworkHandoff = false,
      this.reason,
      this.failedRemoteSource});
}

/// Prepares a selected Music occurrence while the current decoder keeps playing.
abstract interface class ManualMusicPreparer {
  /// A rejected source can report local failure details while returning false.
  Future<bool> prepareMusicSelection(
      IdedVideo entry, Duration startAt, bool Function() isCurrent,
      {bool skipDownload = false,
      void Function(ManualMusicSourceFailure)? onSourceFailure});

  void cancelMusicSelection();
}
