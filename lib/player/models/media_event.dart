class MediaEvent<T> {
  final MediaEventType? type;
  final MediaState state;
  final T? value;

  const MediaEvent({this.type, required this.state, this.value});
}

/// A seek performed by the decoder without a corresponding player command.
class DecoderSeekEvent extends MediaEvent<Duration> {
  DecoderSeekEvent(Duration position)
      : super(
            state: MediaState.playing,
            type: MediaEventType.seek,
            value: position);
}

enum PlaybackFailureReason {
  nadekoMediaRefused,
  separateMediaHost,
  temporaryStreamFailure,
  uploadUnavailable,
  chooseMusicUpload,
  instanceUnavailable,
  rateLimited,
  networkOffline,
}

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
