import '../../videos/models/ided_video.dart';

/// Native opening exhausted the admitted renditions for this selection.
class ManualMusicSourceFailure implements Exception {
  final Object cause;
  final bool canTryInstanceFallback;

  const ManualMusicSourceFailure(this.cause,
      {this.canTryInstanceFallback = false});
}

/// Prepares a selected Music occurrence while the current decoder keeps playing.
abstract interface class ManualMusicPreparer {
  Future<bool> prepareMusicSelection(
      IdedVideo entry, Duration startAt, bool Function() isCurrent,
      {bool skipDownload = false});

  void cancelMusicSelection();
}
