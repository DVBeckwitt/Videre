/// Touch action used when holding the left side of a video.
enum VideoLeftHold {
  rewind1x(1),
  rewind2x(2),
  rewind4x(4),
  fastForward(null),
  off(null);

  const VideoLeftHold(this.rewindRate);

  final double? rewindRate;

  static VideoLeftHold? parse(String? value) => values.asNameMap()[value];
}
