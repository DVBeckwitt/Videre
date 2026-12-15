abstract interface class WatchCastTransport {
  bool get isCurrent;
  bool get isPlaying;
  Duration get position;
  void play();
  void pause();
  void seek(Duration position);
}
