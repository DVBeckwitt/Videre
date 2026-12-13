import 'dart:async';

/// Terminal for this startup. It conveys no evidence about the recording.
class MusicStartupBudgetExceeded implements Exception {
  const MusicStartupBudgetExceeded();
}

/// One foreground operation, through metadata retries and the first native
/// advancement. Actual HTTP reads (including retries) and native opens share
/// the same ceiling across route switches and replacement recordings.
class MusicStartupBudget {
  static MusicStartupBudget? get current {
    final budget = Zone.current[MusicStartupBudget] as MusicStartupBudget?;
    return budget?.finished == true ? null : budget;
  }

  static const _speculation = #videreMusicSpeculation;
  static bool get speculative =>
      Zone.current[_speculation] == true && current == null;

  /// Coalesce only requests subject to the same deadline and cooldown policy.
  static Object? get requestScope =>
      current ?? (speculative ? _speculation : null);

  // Six route probes, one replacement search, and three candidate details
  // fit in the request window. A single plan can still try ten audio formats.
  final int requestLimit;
  final int sourceLimit;
  final int operationLimit;
  final Duration deadline;
  final Duration Function() _elapsed;
  int _requests = 0;
  int _sources = 0;
  bool _finished = false;

  MusicStartupBudget({
    this.requestLimit = 10,
    this.sourceLimit = 10,
    this.operationLimit = 16,
    this.deadline = const Duration(minutes: 3),
    Duration Function()? elapsed,
  }) : _elapsed = elapsed ?? _clock();

  static Duration Function() _clock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  Duration get remaining {
    final left = deadline - _elapsed();
    return left.isNegative ? Duration.zero : left;
  }

  bool get finished => _finished;
  void finish() => _finished = true;

  T run<T>(T Function() operation) => runZoned(operation,
      zoneValues: {MusicStartupBudget: this, _speculation: false});

  /// A prefetch scheduled during a tap has its own lifetime and never spends
  /// the current selection's work allowance.
  static T speculate<T>(T Function() operation) => runZoned(operation,
      zoneValues: {MusicStartupBudget: null, _speculation: true});

  void _check() {
    if (_finished ||
        remaining <= Duration.zero ||
        _requests + _sources >= operationLimit) {
      throw const MusicStartupBudgetExceeded();
    }
  }

  void checkRequestAfter(Duration delay) {
    _check();
    if (_requests >= requestLimit || remaining <= delay) {
      throw const MusicStartupBudgetExceeded();
    }
  }

  void reserveRequest() {
    checkRequestAfter(Duration.zero);
    _requests++;
  }

  void reserveSource() {
    _check();
    if (_sources >= sourceLimit) throw const MusicStartupBudgetExceeded();
    _sources++;
  }
}
