import 'dart:async';

import 'package:logging/logging.dart';

/// Work in the foreground engine can use its live database and network policy.
/// Reconciliation keeps the existing deadline when the schedule is unchanged.
class DesktopPeriodicTask {
  DesktopPeriodicTask(String name) : _log = Logger(name);

  final Logger _log;
  Timer? _timer;
  Duration? _interval;
  Object? _owner;

  void start({
    required Object owner,
    required Duration interval,
    required Future<void> Function(bool Function() current) run,
  }) {
    if (_owner == owner && _interval == interval) return;
    stop();
    _owner = owner;
    _interval = interval;
    var running = false;
    late final Timer timer;
    bool current() => identical(_timer, timer);
    Future<void> tick() async {
      if (running || !current()) return;
      running = true;
      try {
        await run(current);
      } catch (error) {
        _log.warning('Scheduled refresh failed (${error.runtimeType}).');
      } finally {
        running = false;
      }
    }

    _timer = timer = Timer.periodic(interval, (_) => unawaited(tick()));
    unawaited(tick());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _owner = null;
    _interval = null;
  }
}
