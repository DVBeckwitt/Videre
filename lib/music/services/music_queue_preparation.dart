import 'dart:async';

import 'package:flutter/foundation.dart';

/// [buffered] is a playable opening. Only [offline] denotes a verified
/// complete, locally available rendition.
enum MusicPreparationStatus {
  queued,
  preparing,
  buffered,
  offline,
  notPrepared,
  failed,
  openingFailed,
  deferred,
  waitingForWifi,
  waitingForInstance;

  bool get canRetry => this == failed || this == openingFailed;
}

class MusicPreparationCooldown implements Exception {
  final Duration duration;

  const MusicPreparationCooldown(this.duration);
}

class MusicPreparationToken {
  bool _current = true;
  final _cancel = <VoidCallback>[];

  bool get isCurrent => _current;

  /// Interrupt an outstanding read when its queue or playback owner changes.
  void onCancel(VoidCallback callback) {
    if (_current) {
      _cancel.add(callback);
    } else {
      callback();
    }
  }

  void _invalidate() {
    if (!_current) return;
    _current = false;
    for (final cancel in _cancel) {
      cancel();
    }
    _cancel.clear();
  }

  void _finish() {
    _current = false;
    _cancel.clear();
  }
}

/// The player supplies the upcoming queue occurrences in playback order.
/// [probe] is local-only. [warm] must honor cancellation and return buffered
/// only after opening bytes have actually been prepared.
class MusicQueuePreparation<T> extends ChangeNotifier
    implements ValueListenable<Map<String, MusicPreparationStatus>> {
  final String Function(T) idOf;
  final Future<MusicPreparationStatus?> Function(T, MusicPreparationToken)
      probe;
  final Future<MusicPreparationStatus> Function(T, MusicPreparationToken) warm;
  final Future<void> Function(T, MusicPreparationStatus, MusicPreparationToken)?
      prepareCached;
  final Future<void> Function(T, MusicPreparationToken)? preparePrevious;
  final DateTime Function() _now;

  Map<String, MusicPreparationStatus> _statuses = const {};
  @override
  Map<String, MusicPreparationStatus> get value => _statuses;
  ValueListenable<Map<String, MusicPreparationStatus>> get statuses => this;

  List<T> _window = const [];
  T? _previous;
  final _failed = <String, MusicPreparationStatus>{};
  final _retryIds = <String>{};
  MusicPreparationToken? _active;
  Future<void>? _running;
  DateTime? _retryAt;
  Timer? _retryTimer;
  Timer? _verifyTimer;
  int _originGeneration = 0;
  bool _pending = false;
  bool _verifyPending = false;
  bool _disposed = false;

  MusicQueuePreparation({
    required this.idOf,
    required this.probe,
    required this.warm,
    this.prepareCached,
    this.preparePrevious,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  @override
  void addListener(VoidCallback listener) {
    final wasObserved = hasListeners;
    super.addListener(listener);
    if (wasObserved) return;
    _verifyReady();
    _verifyTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      _verifyReady();
    });
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _verifyTimer?.cancel();
      _verifyPending = false;
    }
  }

  static bool _ready(MusicPreparationStatus? status) =>
      status == MusicPreparationStatus.buffered ||
      status == MusicPreparationStatus.offline;

  void _verifyReady() {
    if (_disposed || !_statuses.values.any(_ready)) return;
    _verifyPending = true;
    _running ??= Future.microtask(_drain);
  }

  Future<void> setWindow(List<T> upcoming, {T? previous}) {
    if (_disposed || (listEquals(upcoming, _window) && previous == _previous)) {
      return _running ?? Future.value();
    }
    _active?._invalidate();
    _window = List.unmodifiable(upcoming);
    _previous = previous;
    final ids = _window.map(idOf).toSet();
    _failed.removeWhere((id, _) => !ids.contains(id));
    _statuses = Map.unmodifiable({
      for (final id in ids) id: MusicPreparationStatus.queued,
    });
    notifyListeners();
    return refresh();
  }

  /// Re-probe the current window, including previously completed entries.
  /// Failed requests need a deliberate retry. Neither action lifts an origin
  /// cooldown. Repeated requests join the same serial worker.
  Future<void> refresh({bool retry = false}) {
    if (_disposed || (_window.isEmpty && _previous == null)) {
      return _running ?? Future.value();
    }
    if (retry) _retryIds.addAll(_window.map(idOf));
    _pending = true;
    return _running ??= Future.microtask(_drain);
  }

  /// Retry one queue occurrence. Other failed rows keep their current status.
  Future<void> retry(String id) {
    if (_disposed || !_statuses.containsKey(id)) {
      return _running ?? Future.value();
    }
    _retryIds.add(id);
    return _running ??= Future.microtask(_drain);
  }

  Future<void> _drain() async {
    try {
      while (
          (_pending || _retryIds.isNotEmpty || _verifyPending) && !_disposed) {
        final fullPass = _pending;
        final targets = fullPass ? const <String>{} : Set.of(_retryIds);
        final verifyOnly = !_pending && targets.isEmpty;
        // A preceding pass can fail after the user has requested a retry.
        // Consume that request only when the next serial pass actually starts.
        for (final id in _retryIds) {
          _failed.remove(id);
        }
        _retryIds.clear();
        if (targets.isEmpty) _verifyPending = false;
        _pending = false;
        final window = _window;
        // If a cooldown expires during a local probe, its timer schedules a
        // fresh pass from the first upcoming song. Keep this pass local-only.
        final passStarted = _now();
        for (final entry in window) {
          if (_disposed || !identical(window, _window)) break;
          final id = idOf(entry);
          if (targets.isNotEmpty && !targets.contains(id)) continue;
          if (verifyOnly && (!hasListeners || !_ready(_statuses[id]))) continue;
          await _prepare(entry, id, passStarted, verifyOnly: verifyOnly);
        }
        final previous = _previous;
        if (fullPass && previous != null && identical(window, _window)) {
          await _standby(previous, passStarted);
        }
      }
    } finally {
      _running = null;
    }
  }

  Future<void> _standby(T previous, DateTime passStarted) async {
    final prepare = preparePrevious;
    if (prepare == null || _retryAt?.isAfter(passStarted) == true) return;
    final origin = _originGeneration;
    final token = _active = MusicPreparationToken();
    try {
      await prepare(previous, token);
    } on MusicPreparationCooldown catch (error) {
      if (!_disposed && origin == _originGeneration) _defer(error.duration);
    } catch (_) {
      // A failed previous-track standby has no upcoming occurrence to report.
    } finally {
      token._finish();
      _active = null;
    }
  }

  Future<void> _prepare(T entry, String id, DateTime passStarted,
      {required bool verifyOnly}) async {
    final token = _active = MusicPreparationToken();
    final origin = _originGeneration;
    MusicPreparationStatus? verified;
    MusicPreparationStatus? status;
    if (!verifyOnly) _publish(id, MusicPreparationStatus.preparing);
    try {
      if (!token.isCurrent) return;
      status = await probe(entry, token);
      if (!token.isCurrent) return;
      if (status == null) {
        if (verifyOnly) {
          status = MusicPreparationStatus.notPrepared;
        } else if (_failed[id] case final failure?) {
          status = failure;
        } else if (_retryAt?.isAfter(passStarted) == true) {
          status = MusicPreparationStatus.waitingForInstance;
        } else {
          status = await warm(entry, token);
        }
      } else if (!verifyOnly &&
          _ready(status) &&
          _retryAt?.isAfter(passStarted) != true) {
        // A former distant opening can now occupy the adjacent standby.
        // A passive cache verification never starts a decoder.
        verified = status;
        await prepareCached?.call(entry, status, token);
      }
    } on MusicPreparationCooldown catch (error) {
      // The deadline still applies if the queue changed while this request
      // was waiting for response headers from the same server.
      if (!_disposed && origin == _originGeneration) _defer(error.duration);
      status = verified ?? MusicPreparationStatus.waitingForInstance;
    } catch (_) {
      // Optional decoder setup cannot invalidate locally verified bytes.
      status = verified ?? MusicPreparationStatus.failed;
    } finally {
      if (token.isCurrent && status != null) {
        if (status.canRetry) {
          _failed[id] = status;
        } else {
          _failed.remove(id);
        }
        _publish(id, status);
      }
      token._finish();
      _active = null;
    }
  }

  void _defer(Duration duration) {
    final delay =
        duration > Duration.zero ? duration : const Duration(seconds: 30);
    _retryAt = _now().add(delay);
    _retryTimer?.cancel();
    _scheduleRetry(delay);
  }

  void _scheduleRetry(Duration delay) {
    const minimum = Duration(milliseconds: 1);
    _retryTimer = Timer(delay < minimum ? minimum : delay, () {
      final deadline = _retryAt;
      if (deadline == null || _disposed) return;
      final remaining = deadline.difference(_now());
      if (remaining > Duration.zero) {
        // Timer resolution can be coarser than the server's deadline.
        _scheduleRetry(remaining);
      } else {
        unawaited(refresh());
      }
    });
  }

  void _publish(String id, MusicPreparationStatus status) {
    if (_statuses[id] == status) return;
    _statuses = Map.unmodifiable({..._statuses, id: status});
    notifyListeners();
  }

  /// Keep the server deadline across queue edits and foreground switches.
  /// The owner may clear it when switching to a different backend origin.
  void reset({bool clearCooldown = false}) {
    if (_disposed) return;
    if (clearCooldown) {
      _originGeneration++;
      _retryTimer?.cancel();
      _retryAt = null;
    }
    _pending = false;
    _verifyPending = false;
    _retryIds.clear();
    _active?._invalidate();
    _window = const [];
    _previous = null;
    _failed.clear();
    _statuses = const {};
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    reset(clearCooldown: true);
    _disposed = true;
    _verifyTimer?.cancel();
    super.dispose();
  }
}
