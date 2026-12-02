import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

/// Coordinates live and durable playback checkpoints with history changes.
class PlaybackSessionPersistence {
  static final _databases = Expando<Map<String, PlaybackSessionPersistence>>();
  static final _log = Logger('MiniPlayerController');

  static PlaybackSessionPersistence forProfile(Object database, String id) =>
      (_databases[database] ??= {})
          .putIfAbsent(id, PlaybackSessionPersistence.new);

  static final revision = ValueNotifier<int>(0);

  static Future<void> _pendingWrites = Future.value();
  static Future<void> get pendingWrites => _pendingWrites;

  static Future<T> enqueue<T>(Future<T> Function() write) {
    final result = _pendingWrites.then((_) => write());
    _pendingWrites = result.then<void>((_) {}, onError: (Object error) {
      _log.warning('Could not save playback queues', error.runtimeType);
    });
    return result;
  }

  ({Object write, String value})? heldMusic;
  int _pendingResets = 0;
  bool get resetting => _pendingResets > 0;

  int _resetRevision = 0;
  int get resetRevision => _resetRevision;

  /// A deletion follows all previously queued saves. Hide the preview while
  /// it is pending, then keep the discarded checkpoint out of memory too.
  Future<void> reset(Future<void> Function() remove) {
    _pendingResets++;
    final result = enqueue(() async {
      try {
        await remove();
        heldMusic = null;
        _resetRevision++;
      } finally {
        _pendingResets--;
        revision.value++;
      }
    });
    revision.value++;
    return result;
  }
}
