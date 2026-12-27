import 'dart:async';

import '../../globals.dart' show service;
import '../../network/http_request_cancellation.dart';
import '../../service.dart' show PreparedMusicMetadata;
import '../../videos/models/video.dart';
import 'music_catalog_service.dart' show MusicMetadataFailures;
import 'music_recommendation_playability.dart';

/// One foreground Discover selection. Catalog requests and swipes never wait
/// for this queue. Reorder work that hasn't started as the visible page moves.
final class MusicDiscoveryChecks {
  MusicDiscoveryChecks(this._proof, this._current, this._onResult)
      : _route = _proof.routeFailureRevision;

  final MusicRecommendationPlayability _proof;
  final bool Function() _current;
  final void Function(Video song) _onResult;
  final int _route;
  final _cancel = HttpRequestCancellation();
  final _incomplete = MusicMetadataFailures();
  final _attempted = <String>{};
  final _pending = <String, Video>{};
  final _running = <String>{};
  final _unconfirmed = <String, Timer>{};
  final _selection = <String, Video>{};
  bool _catalogBusy = false;
  bool _backedOff = false;

  bool get routeFailed => _proof.routeFailureRevision != _route;
  bool get incompleteMetadata => _incomplete.exhausted;

  bool checking(String id) =>
      !routeFailed &&
      !incompleteMetadata &&
      (_pending.containsKey(id) || _running.contains(id));

  bool _unknown(Video song) =>
      !_proof.isKnownPlayable(song) &&
      !_proof.isKnownUnplayable(song) &&
      !_proof.excludedFromDiscovery(song);

  void update(Iterable<Video> songs, {required bool catalogBusy}) {
    if (incompleteMetadata) return;
    _catalogBusy = catalogBusy;
    _selection.clear();
    _pending.clear();
    for (final song in songs) {
      _selection[song.videoId] = song;
      if (!_attempted.contains(song.videoId) && _unknown(song)) {
        _pending[song.videoId] = song;
      }
    }
    _unconfirmed.removeWhere((id, timer) {
      if (_selection.containsKey(id)) return false;
      timer.cancel();
      return true;
    });
    if (_pending.isNotEmpty || _unconfirmed.isNotEmpty) {
      scheduleMicrotask(_start);
    }
  }

  void cancel() {
    for (final timer in _unconfirmed.values) {
      timer.cancel();
    }
    _unconfirmed.clear();
    _selection.clear();
    _pending.clear();
    _cancel.cancel();
  }

  bool get _active =>
      !_cancel.isCancelled &&
      _current() &&
      !routeFailed &&
      !incompleteMetadata &&
      !_proof.waitingForSelectedPlayback;

  void _start() {
    // On a congested connection, give the catalog a lane back. Continue
    // checking songs while it fills, and recover both slots once it settles.
    final limit = _catalogBusy && _backedOff
        ? 1
        : MusicRecommendationPlayability.maximumConcurrent;
    while (_pending.isNotEmpty && _running.length < limit && _active) {
      final id = _pending.keys.first;
      final song = _pending.remove(id)!;
      _attempted.add(id);
      _running.add(id);
      unawaited(_check(song));
    }
    // Retry one at a time, in current page order, only after the first pass
    // and catalog requests have released their slots. Never hold up a swipe.
    if (_catalogBusy ||
        _running.isNotEmpty ||
        _unconfirmed.isEmpty ||
        !_active) {
      return;
    }
    for (final entry in _selection.entries) {
      if (_unconfirmed[entry.key]?.isActive != false) continue;
      _unconfirmed.remove(entry.key);
      if (!_unknown(entry.value)) continue;
      _running.add(entry.key);
      unawaited(_check(entry.value, retry: true));
      break;
    }
  }

  Future<void> _check(Video song, {bool retry = false}) async {
    try {
      service.prioritizePreparedMusic(_selection.keys);
      // The five-second verification budget starts only when a slot opens.
      await _cancel.run(() => _proof.filter([song],
          toVideo: (video) => video,
          discovery: true,
          onMetadataResult: (incomplete) {
            if (_selection.containsKey(song.videoId)) {
              _incomplete.record(incomplete);
            }
          },
          isCurrent: () => _active));
      if (!retry &&
          _active &&
          _selection.containsKey(song.videoId) &&
          _unknown(song)) {
        _backedOff = true;
        _unconfirmed[song.videoId] =
            Timer(MusicRecommendationPlayability.unknownLifetime, _start);
      }
    } on HttpRequestCancelled {
      // Leaving this selection or starting playback retires pending work.
    } finally {
      _running.remove(song.videoId);
      if (!_cancel.isCancelled && _current()) {
        _onResult(song);
      }
      _start();
    }
  }
}
