/// Owns the single detached, source-bound decoder across Music and Watch.
final class PausedMediaDecoderSlot {
  static PausedMediaDecoderSlot? _active;

  PausedMediaDecoderSlot._();

  static PausedMediaDecoderSlot? tryAcquire() {
    if (_active != null) return null;
    return _active = PausedMediaDecoderSlot._();
  }

  void release() {
    if (identical(_active, this)) _active = null;
  }
}
