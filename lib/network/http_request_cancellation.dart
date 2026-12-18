import 'dart:async';

/// Carries cancellation through the existing client and redirect policy
/// without adding a header or closing a shared client.
class HttpRequestCancellation {
  static final _key = Object();

  static HttpRequestCancellation? get current =>
      Zone.current[_key] as HttpRequestCancellation?;

  final _abort = <void Function()>{};
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  Future<T> run<T>(Future<T> Function() request) async {
    throwIfCancelled();
    return runZoned(request, zoneValues: {_key: this});
  }

  void throwIfCancelled() {
    if (_cancelled) throw const HttpRequestCancelled();
  }

  /// Returns a function that releases the transport's cancellation callback.
  void Function() onCancel(void Function() abort) {
    if (_cancelled) {
      abort();
    } else {
      _abort.add(abort);
    }
    return () => _abort.remove(abort);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    try {
      for (final abort in _abort.toList()) {
        // An earlier abort can synchronously finish another request and
        // detach that request's callback from the same cancellation scope.
        if (_abort.remove(abort)) abort();
      }
    } finally {
      _abort.clear();
    }
  }
}

class HttpRequestCancelled implements Exception {
  const HttpRequestCancelled();
}
