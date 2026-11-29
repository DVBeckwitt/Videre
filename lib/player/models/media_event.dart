class MediaEvent<T> {
  final MediaEventType? type;
  final MediaState state;
  final T? value;

  const MediaEvent({this.type, required this.state, this.value});
}

enum PlaybackFailureReason { separateMediaHost, temporaryStreamFailure }

enum MediaEventType {
  aspectRatioChanged,
  play,
  pause,
  seek,
  speedChanged,
  pitchChanged,
  durationChanged,
  bufferChanged,
  progress,
  // Actual decoder position; never animated/extrapolated UI progress.
  playbackSample,
  volumeChanged,
  fullScreenChanged,
  miniDisplayChanged,
  sponsorSkipped,
  backendRetry,
  metadataRetry,
}

enum MediaState {
  idle,
  loading,
  buffering,
  playing,
  pause,
  ready,
  error,
  completed;
}
