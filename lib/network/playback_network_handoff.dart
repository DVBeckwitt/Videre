import 'dart:async';

import 'connectivity.dart';

enum PlaybackNetworkRecovery { retry, offline, unchanged, stale, inProgress }

/// The current route is known to be unavailable after bounded handoff recovery.
class PlaybackNetworkOffline implements Exception {
  const PlaybackNetworkOffline();

  @override
  String toString() => 'No usable network connection.';
}

/// Another layer already owns recovery for this same playback occurrence.
class PlaybackNetworkRecoveryInProgress implements Exception {
  const PlaybackNetworkRecoveryInProgress();
}

/// Shared operation/occurrence budget for recovery from default-route changes.
/// Observations alone never restart playback or poll a buffered player.
class PlaybackNetworkHandoff {
  final Duration evidenceWindow;
  final Duration settleWindow;
  final Duration evidenceWait;
  final Duration settleDuration;
  final Duration retryCooldown;
  final Stopwatch _clock;

  final Stream<NetworkRouteSnapshot>? _changes;
  final Future<NetworkRouteSnapshot?> Function() _readRoute;
  StreamSubscription<NetworkRouteSnapshot>? _subscription;
  NetworkRouteSnapshot? _snapshot;
  Completer<void> _changed = Completer<void>();
  Duration? _transitionAt;
  Duration? _lastRetry;
  Duration _beganAt = Duration.zero;
  int _transition = 0;
  int _consumedTransition = 0;
  bool _monitoring = false;
  bool _initializing = true;
  bool _disposed = false;
  Object? _occurrence;
  Completer<PlaybackNetworkRecovery>? _recovery;

  PlaybackNetworkHandoff({
    Stream<NetworkRouteSnapshot>? changes,
    Future<NetworkRouteSnapshot?> Function()? readRoute,
    this.evidenceWindow = const Duration(seconds: 8),
    this.evidenceWait = const Duration(milliseconds: 800),
    this.settleWindow = const Duration(seconds: 5),
    this.settleDuration = const Duration(milliseconds: 350),
    this.retryCooldown = const Duration(seconds: 3),
    Stopwatch? clock,
  })  : _changes = changes,
        _readRoute = readRoute ?? readNetworkRoute,
        _clock = (clock ?? Stopwatch())..start() {
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    // Do not subscribe to an unsupported native event plugin. Its legacy
    // connectivity signals still serve existing consumers independently.
    if (_changes != null) _listen(_changes);
    final initial = await _readSnapshot();
    if (_disposed) return;
    if (initial != null) _observe(initial);
    if (initial != null && _changes == null) {
      _listen(networkRouteChanges);
      // Other engine consumers may already have subscribed and observed a
      // callback between the initial method read and our stream subscription.
      // Reconcile independently; older replies cannot overwrite newer events.
      final latest = await _readSnapshot();
      if (_disposed) return;
      if (latest != null) _observe(latest);
    }
    _initializing = false;
    _wake();
  }

  Future<NetworkRouteSnapshot?> _readSnapshot() async {
    try {
      return await _readRoute();
    } catch (_) {
      return null;
    }
  }

  void _listen(Stream<NetworkRouteSnapshot> changes) {
    _monitoring = true;
    _subscription = changes.listen(
      _observe,
      onError: (Object _) {
        _monitoring = false;
        _snapshot = null;
        _wake();
      },
      onDone: () {
        _monitoring = false;
        _snapshot = null;
        _wake();
      },
    );
  }

  void _observe(NetworkRouteSnapshot snapshot) {
    if (_disposed) return;
    final previous = _snapshot;
    if (previous != null && snapshot.revision <= previous.revision) return;
    _snapshot = snapshot;
    if (previous != null && snapshot.differsFrom(previous)) {
      ++_transition;
      _transitionAt = _clock.elapsed;
    }
    _wake();
  }

  void _wake() {
    final signal = _changed;
    _changed = Completer<void>();
    if (!signal.isCompleted) signal.complete();
  }

  void begin(Object occurrence) {
    if (_disposed || _occurrence == occurrence) return;
    _occurrence = occurrence;
    _beganAt = _clock.elapsed;
    _consumedTransition = _transition;
    _lastRetry = null;
    _recovery = null;
    _wake();
  }

  bool _current(Object occurrence) => !_disposed && _occurrence == occurrence;

  bool _recentEvidence() {
    final transitionAt = _transitionAt;
    return transitionAt != null &&
        transitionAt >= _beganAt &&
        _clock.elapsed - transitionAt <= evidenceWindow &&
        _transition > _consumedTransition;
  }

  bool get _unusable =>
      _snapshot != null && (!_snapshot!.online || !_snapshot!.ready);

  /// A caller may keep its ordinary synchronous recovery path when the native
  /// route capability is unavailable. A pending initial read still has a bounded
  /// chance to establish support and receive a delayed route event.
  bool get canObserveRouteChanges =>
      !_disposed && (_initializing || _monitoring || _snapshot != null);

  /// Non-consuming check for deferring speculative alternate routes while a
  /// known default-route transition may account for a slow opening.
  bool hasRecentTransition(Object occurrence) =>
      _current(occurrence) && (_recentEvidence() || _unusable);

  /// Give delayed Android callbacks a brief chance to identify a handoff
  /// before a soft opening deadline starts speculative alternate work.
  Future<bool> waitForRecentTransition(
    Object occurrence,
    bool Function() isCurrent,
  ) async {
    final deadline = _clock.elapsed + evidenceWait;
    while (_current(occurrence) &&
        isCurrent() &&
        !hasRecentTransition(occurrence) &&
        (_monitoring || _initializing) &&
        _clock.elapsed < deadline) {
      await _waitUntil(deadline);
    }
    return isCurrent() && hasRecentTransition(occurrence);
  }

  Future<void> _waitUntil(Duration deadline) async {
    final remaining = deadline - _clock.elapsed;
    if (remaining <= Duration.zero) return;
    await _changed.future.timeout(remaining, onTimeout: () {});
  }

  /// Only call for a positively classified network transport failure or an
  /// interrupted network opening. The caller owns the original exception,
  /// scope validation, and retrying the same authorized source.
  Future<PlaybackNetworkRecovery> recover({
    required Object occurrence,
    required bool transportFailure,
    required bool Function() isCurrent,
  }) async {
    bool active() => _current(occurrence) && isCurrent();

    if (!active()) return PlaybackNetworkRecovery.stale;
    if (!transportFailure) return PlaybackNetworkRecovery.unchanged;

    final existing = _recovery;
    if (existing != null) {
      // Before evidence arrives the owner may still determine this was a real
      // stable-route failure. Only suppress another layer if that decision
      // actually confirms a handoff or offline outcome.
      final decision = await existing.future;
      if (!active()) return PlaybackNetworkRecovery.stale;
      if (decision == PlaybackNetworkRecovery.stale) {
        // The prior layer may have lost its operation guard without changing
        // the media occurrence. Let the still-current waiting layer decide.
        return recover(
          occurrence: occurrence,
          transportFailure: transportFailure,
          isCurrent: isCurrent,
        );
      }
      return switch (decision) {
        PlaybackNetworkRecovery.retry ||
        PlaybackNetworkRecovery.offline =>
          PlaybackNetworkRecovery.inProgress,
        _ => decision,
      };
    }
    final attempt = _recovery = Completer<PlaybackNetworkRecovery>();
    var decision = PlaybackNetworkRecovery.unchanged;
    try {
      decision = await _recoverDecision(active);
      return decision;
    } finally {
      attempt.complete(decision);
      if (identical(_recovery, attempt)) _recovery = null;
    }
  }

  Future<PlaybackNetworkRecovery> _recoverDecision(
      bool Function() active) async {
    final evidenceDeadline = _clock.elapsed + evidenceWait;
    while (active() &&
        !_recentEvidence() &&
        !_unusable &&
        (_monitoring || _initializing) &&
        _clock.elapsed < evidenceDeadline) {
      await _waitUntil(evidenceDeadline);
    }
    if (!active()) return PlaybackNetworkRecovery.stale;
    final evidence = _recentEvidence();
    if (!evidence && !_unusable) {
      return PlaybackNetworkRecovery.unchanged;
    }

    final settleDeadline = _clock.elapsed + settleWindow;
    while (active() && _clock.elapsed < settleDeadline) {
      final route = _snapshot;
      if (route == null) return PlaybackNetworkRecovery.unchanged;
      final transitionAt = _transitionAt;
      if (route.online &&
          route.ready &&
          transitionAt != null &&
          transitionAt >= _beganAt &&
          _transition > _consumedTransition) {
        var retryAt = transitionAt + settleDuration;
        final lastRetry = _lastRetry;
        if (lastRetry != null) {
          // Keep new route evidence during the cooldown. A rapid switch can
          // interrupt the previous retry, so wait for both bounds before
          // consuming the coalesced transitions.
          final cooldownEndsAt = lastRetry + retryCooldown;
          if (cooldownEndsAt > retryAt) retryAt = cooldownEndsAt;
        }
        if (_clock.elapsed >= retryAt) {
          // Consume the entire burst of route changes, not individual
          // callbacks during the same handoff. A later genuine transition
          // in this long-running media occurrence has its own budget.
          _consumedTransition = _transition;
          _lastRetry = _clock.elapsed;
          return PlaybackNetworkRecovery.retry;
        }
        await _waitUntil(retryAt < settleDeadline ? retryAt : settleDeadline);
      } else {
        await _waitUntil(settleDeadline);
      }
    }
    if (!active()) return PlaybackNetworkRecovery.stale;
    final latest = _snapshot;
    return latest != null && (!latest.online || !latest.ready)
        ? PlaybackNetworkRecovery.offline
        : PlaybackNetworkRecovery.unchanged;
  }

  void dispose() {
    _disposed = true;
    _occurrence = null;
    _wake();
    unawaited(_subscription?.cancel());
    _subscription = null;
  }
}
