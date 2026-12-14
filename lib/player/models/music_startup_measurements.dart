part of 'music_playback_trace.dart';

enum MusicStartupDecoder { standby, prewarmed, fresh, unknown }

typedef MusicStartupLatency = ({
  int count,
  int? averageMs,
  int? medianMs,
  int? p95Ms
});

typedef MusicPreloadCounts = ({
  int started,
  int readyUsed,
  int joined,
  int joinedUsed,
  int unused,
  int pending,
});

typedef MusicStartupSummary = ({
  int completed,
  int failed,
  int abandoned,
  int endedWithoutProgress,
  MusicStartupLatency progress,
  MusicStartupLatency ready,
  Map<MusicStartupDecoder, MusicStartupLatency> byDecoder,
  MusicPreloadCounts preloads,
});

/// Opt-in measurements for the current profile and process. The recent
/// window holds completed attempts. Preload counts span the current session.
class MusicStartupMeasurements {
  static const _sampleLimit = 120;
  static MusicStartupMeasurements? _active;

  final bool Function() _permitted;
  final _recent = Queue<
      ({
        MusicPlaybackOutcome outcome,
        int progressMs,
        int? readyMs,
        MusicStartupDecoder decoder
      })>();
  int _preloadsStarted = 0;
  int _preloadsJoined = 0;
  int _preloadsUsedReady = 0;
  int _preloadsUsedJoined = 0;
  int _preloadsUnused = 0;

  MusicStartupMeasurements._(this._permitted);

  static MusicStartupMeasurements? get _current {
    refreshPrivacy();
    return _active;
  }

  static bool get available => _allowed(MusicPlaybackTrace._privacyGate());

  static bool start() {
    if (_current != null) return true;
    final permitted = MusicPlaybackTrace._privacyGate();
    if (!_allowed(permitted)) return false;
    _active = MusicStartupMeasurements._(permitted);
    playbackHistoryRevision.addListener(refreshPrivacy);
    return true;
  }

  static void stop() {
    _active?._recent.clear();
    _active = null;
    playbackHistoryRevision.removeListener(refreshPrivacy);
  }

  /// Called after profile selection and changes to history privacy.
  static void refreshPrivacy() {
    final active = _active;
    if (active != null && !_allowed(active._permitted)) stop();
  }

  static MusicStartupSummary? get summary => _current?._summarize();

  static bool _allowed(bool Function() permitted) {
    try {
      return permitted();
    } on Object {
      return false;
    }
  }

  void _record(MusicPlaybackOutcome outcome, int progressMs, int? readyMs,
      MusicStartupDecoder decoder) {
    if (!identical(this, _current)) return;
    if (_recent.length == _sampleLimit) _recent.removeFirst();
    _recent.addLast((
      outcome: outcome,
      progressMs: progressMs,
      readyMs: readyMs,
      decoder: decoder,
    ));
  }

  MusicStartupSummary _summarize() {
    final starts = _recent
        .where((attempt) => attempt.outcome == MusicPlaybackOutcome.played);
    int count(MusicPlaybackOutcome outcome) =>
        _recent.where((attempt) => attempt.outcome == outcome).length;

    return (
      completed: _recent.length,
      failed: count(MusicPlaybackOutcome.failed),
      abandoned: count(MusicPlaybackOutcome.cancelled),
      endedWithoutProgress: count(MusicPlaybackOutcome.endedWithoutProgress),
      progress: _latency(starts.map((attempt) => attempt.progressMs)),
      ready:
          _latency(starts.map((attempt) => attempt.readyMs).whereType<int>()),
      byDecoder: Map.unmodifiable({
        for (final decoder in MusicStartupDecoder.values)
          decoder: _latency(starts
              .where((attempt) => attempt.decoder == decoder)
              .map((attempt) => attempt.progressMs)),
      }),
      preloads: (
        started: _preloadsStarted,
        readyUsed: _preloadsUsedReady,
        joined: _preloadsJoined,
        joinedUsed: _preloadsUsedJoined,
        unused: _preloadsUnused,
        pending: _preloadsStarted -
            _preloadsUsedReady -
            _preloadsUsedJoined -
            _preloadsUnused,
      ),
    );
  }

  static MusicStartupLatency _latency(Iterable<int> times) {
    final sorted = times.toList()..sort();
    final count = sorted.length;
    if (count == 0) {
      return (count: 0, averageMs: null, medianMs: null, p95Ms: null);
    }
    final totalMs = sorted.fold(0, (sum, time) => sum + time);
    return (
      count: count,
      averageMs: (totalMs / count).round(),
      medianMs: (sorted[(count - 1) ~/ 2] + sorted[count ~/ 2]) ~/ 2,
      p95Ms: sorted[(count * 95 + 99) ~/ 100 - 1],
    );
  }
}

/// Tracks one admitted preload using counts alone. Joining a request and
/// returning its response to playback are separate observations.
class MusicPreloadMeasurement {
  final MusicStartupMeasurements _measurements;
  bool _joined = false;
  bool _closed = false;

  MusicPreloadMeasurement._(this._measurements);

  bool get _current =>
      identical(_measurements, MusicStartupMeasurements._current);

  void joined() {
    if (_closed || _joined || !_current) return;
    _joined = true;
    _measurements._preloadsJoined++;
  }

  void usedReady() {
    if (_closed || !_current) return;
    _closed = true;
    if (_joined) {
      _measurements._preloadsUsedJoined++;
    } else {
      _measurements._preloadsUsedReady++;
    }
  }

  void unused() {
    if (_closed || !_current) return;
    _closed = true;
    _measurements._preloadsUnused++;
  }
}
