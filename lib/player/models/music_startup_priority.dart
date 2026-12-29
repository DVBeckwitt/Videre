import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../network/http_request_cancellation.dart';
import 'music_startup_budget.dart';

/// Keeps optional Music work out of the initial metadata and decoder window.
abstract final class MusicStartupPriority {
  static const _maximum = Duration(seconds: 20);
  static const _foreground = #videreSelectedMusicStartup;
  static final _active = ValueNotifier(false);
  static final _revision = ValueNotifier(0);
  static final _windows = <Object, ({Object request, Timer expiry})>{};

  static ValueListenable<bool> get active => _active;

  static bool ownsWindow(Object owner, Object request) =>
      identical(_windows[owner]?.request, request);

  /// Only explicitly selected prerequisites can bypass their own wait. For
  /// example, an artist request may resolve a song before mounting a decoder.
  static bool get forSelectedPlayback {
    final selected = Zone.current[_foreground] as MusicStartupBudget? ??
        MusicStartupBudget.current;
    return selected != null &&
        _windows.values.any((window) => identical(window.request, selected));
  }

  static T runSelected<T>(MusicStartupBudget budget, T Function() operation) =>
      runZoned(operation, zoneValues: {_foreground: budget});

  static T runUnselected<T>(T Function() operation) =>
      runZoned(operation, zoneValues: {_foreground: null});

  static void begin(Object owner, Object request) {
    final previous = _windows[owner];
    if (identical(previous?.request, request)) return;
    previous?.expiry.cancel();
    _windows[owner] =
        (request: request, expiry: Timer(_maximum, () => end(owner, request)));
    _active.value = true;
    _revision.value++;
  }

  static void end(Object owner, Object request) {
    final window = _windows[owner];
    if (window == null || !identical(window.request, request)) return;
    _windows.remove(owner);
    window.expiry.cancel();
    // A replacement tap can retire an old request and acquire its own window
    // in the same turn. Avoid briefly reopening background admission.
    scheduleMicrotask(() => _active.value = _windows.isNotEmpty);
  }

  /// Counts only time when background work is admitted. The returned callback
  /// cancels the timeout even while it is paused.
  static VoidCallback scheduleBackgroundTimeout(
      Duration limit, VoidCallback onTimeout,
      {DateTime Function()? now}) {
    final clock = now ?? DateTime.now;
    var remaining = limit;
    DateTime? deadline;
    Timer? timer;
    late final VoidCallback cancel;
    void updateTimer() {
      if (_active.value) {
        timer?.cancel();
        remaining = deadline?.difference(clock()) ?? remaining;
        return;
      }
      deadline = clock().add(remaining);
      timer = Timer(remaining, () {
        cancel();
        onTimeout();
      });
    }

    cancel = () {
      timer?.cancel();
      _active.removeListener(updateTimer);
    };
    _active.addListener(updateTimer);
    updateTimer();
    return cancel;
  }

  static Future<void> waitForBackground(
      {required Future<void> Function() checkCurrent,
      bool Function()? hasForegroundOwner}) async {
    await checkCurrent();
    if (forSelectedPlayback) return;
    while (_active.value && hasForegroundOwner?.call() != true) {
      final ended = Completer<void>();
      void changed() {
        if (!_active.value && !ended.isCompleted) ended.complete();
      }

      _active.addListener(changed);
      try {
        // Cancellation callbacks belong to the original view/route and may
        // change even if no player event arrives to end the priority window.
        await ended.future
            .timeout(const Duration(milliseconds: 250), onTimeout: () {});
      } finally {
        _active.removeListener(changed);
      }
      await checkCurrent();
    }
  }

  /// A verification request gives an incoming startup the transport and
  /// retries only if the original view and route are still current.
  static Future<T> runBackground<T>(
      {required Future<void> Function() checkCurrent,
      required Future<T> Function() read,
      bool Function()? hasForegroundOwner}) async {
    if (forSelectedPlayback) {
      await checkCurrent();
      return read();
    }
    final parent = HttpRequestCancellation.current;
    Future<void> admitted() async {
      parent?.throwIfCancelled();
      await checkCurrent();
      parent?.throwIfCancelled();
    }

    while (true) {
      await waitForBackground(
          checkCurrent: admitted, hasForegroundOwner: hasForegroundOwner);
      final request = HttpRequestCancellation();
      var yielded = false;
      void pause() {
        if (!_active.value || hasForegroundOwner?.call() == true) return;
        yielded = true;
        request.cancel();
      }

      final detach = parent?.onCancel(request.cancel);
      _revision.addListener(pause);
      final T result;
      try {
        pause();
        result = await request.run(read);
      } on HttpRequestCancelled {
        if (!yielded) rethrow;
        continue;
      } finally {
        _revision.removeListener(pause);
        detach?.call();
      }
      // A fully delivered response needs no replay even if the selection
      // started before this continuation ran.
      await waitForBackground(
          checkCurrent: admitted, hasForegroundOwner: hasForegroundOwner);
      return result;
    }
  }
}
