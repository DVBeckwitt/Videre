/// Paces background Discover metadata reads on one Music connection.
///
/// The caller owns the in-flight requests and any stricter server cooldowns.
/// This policy never limits a song selected for playback.
final class MusicDiscoveryPacing {
  MusicDiscoveryPacing({DateTime Function()? now}) : _now = now ?? DateTime.now;

  /// A slow request keeps its chance to finish. A spare worker may check
  /// another candidate without waiting for the transport timeout.
  static const softDeadline = Duration(seconds: 4);
  static const _backoff = Duration(seconds: 10);
  static const _historyLifetime = Duration(minutes: 1);

  final DateTime Function() _now;
  DateTime? _lastResult;
  DateTime? _pausedUntil;
  bool _timedOut = false;
  bool _established = false;
  int _healthy = 0;
  int _width = 2;

  DateTime _readClock() {
    final now = _now();
    final previous = _lastResult;
    if (previous != null &&
        (now.isBefore(previous) ||
            now.difference(previous) >= _historyLifetime)) {
      _lastResult = null;
      _pausedUntil = null;
      _timedOut = false;
      _established = false;
      _healthy = 0;
      _width = 2;
    }
    return now;
  }

  Duration get retryAfter {
    final now = _readClock();
    final until = _pausedUntil;
    return until != null && until.isAfter(now)
        ? until.difference(now)
        : Duration.zero;
  }

  /// Total permitted concurrency, including [slowInFlight] requests already
  /// running for at least [softDeadline]. Never cancel a read on a reduction.
  int concurrency({required bool serial, int slowInFlight = 0}) {
    if (retryAfter > Duration.zero) return 0;
    if (serial || _width == 1) return 1;
    return slowInFlight > 0 ? 3 : _width;
  }

  /// Record the transport outcome once per lookup. A valid response counts
  /// even if its recording is not music. Exclude cancellations and server
  /// cooldowns. Only genuine timeouts count toward the local pause.
  void record(Duration elapsed,
      {required bool success, bool timedOut = false}) {
    assert(!success || !timedOut);
    final now = _readClock();
    final until = _pausedUntil;
    // A late reply from before the pause cannot count as a recovery probe.
    if (until != null && !timedOut && now.difference(until) < elapsed) return;
    _lastResult = now;
    if (timedOut && _timedOut) {
      // Concurrent failures extend the pause from the most recent timeout.
      _pausedUntil = now.add(_backoff);
    } else if (success) {
      _timedOut = false;
      _pausedUntil = null;
    }
    if (timedOut) _timedOut = true;
    if (!success) _established = false;
    if (!success || elapsed >= softDeadline) {
      _healthy = 0;
      // A busy but working route can take four seconds to answer a single
      // request. Avoid serializing the next page after each such response.
      _width = _established ? 2 : 1;
      return;
    }
    _healthy++;
    if (_healthy >= 4) {
      _established = true;
      _width = 3;
    } else if (until != null || _healthy >= 2) {
      _width = 2;
    }
  }
}
