/// Android transport integration is registered automatically by Flutter.
///
/// The application configures it through the `videre/proxy` method channel.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// App-private, evictable playback bytes; saved downloads are never affected.
class PlaybackCacheStatus {
  final bool supported;
  final bool enabled;
  final int maxBytes;
  final int usedBytes;

  const PlaybackCacheStatus({
    this.supported = false,
    this.enabled = false,
    this.maxBytes = 512 * 1024 * 1024,
    this.usedBytes = 0,
  });

  factory PlaybackCacheStatus.fromMap(Map<Object?, Object?> value) =>
      PlaybackCacheStatus(
        supported: value['supported'] == true,
        enabled: value['enabled'] == true,
        maxBytes: (value['maxBytes'] as num?)?.toInt() ?? 512 * 1024 * 1024,
        usedBytes: (value['usedBytes'] as num?)?.toInt() ?? 0,
      );
}

enum CachedMusicRemoval { removed, missing, inUse }

/// "complete" requires the existing decoder-confirmed offline cache proof.
enum MusicOpeningState { unavailable, missing, buffered, complete }

abstract final class PlaybackCache {
  static const _channel = MethodChannel('videre/proxy');
  static int _lastOpeningRequestId = 0;

  static int nextMusicOpeningRequestId() => ++_lastOpeningRequestId;
  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<PlaybackCacheStatus> _statusCall(String method,
      [Map<String, Object?>? arguments]) async {
    if (!supported) return const PlaybackCacheStatus();
    try {
      final value =
          await _channel.invokeMapMethod<Object?, Object?>(method, arguments);
      return PlaybackCacheStatus.fromMap(value ?? const {});
    } on MissingPluginException {
      return const PlaybackCacheStatus();
    }
  }

  static Future<PlaybackCacheStatus> status() =>
      _statusCall('playbackCacheStatus');

  static Future<PlaybackCacheStatus> configure({
    required bool enabled,
    required int maxBytes,
  }) =>
      _statusCall(
          'configurePlaybackCache', {'enabled': enabled, 'maxBytes': maxBytes});

  static Future<PlaybackCacheStatus> clear() =>
      _statusCall('clearPlaybackCache');

  static Future<MusicOpeningState> _opening(
      String method, Map<String, Object?> arguments) async {
    if (!supported) return MusicOpeningState.unavailable;
    try {
      final value = await _channel.invokeMethod<String>(method, arguments);
      return MusicOpeningState.values.byName(value ?? 'unavailable');
    } on MissingPluginException {
      return MusicOpeningState.unavailable;
    }
  }

  /// Checks the current spans for an account's song before resolving its URL.
  static Future<MusicOpeningState> musicOpening(
          Map<String, Object?> owner, String contentId,
          {String? rendition, bool currentRangesOnly = false}) =>
      _opening('musicOpening', {
        ...owner,
        'contentId': contentId,
        if (rendition != null) 'rendition': rendition,
        if (currentRangesOnly) 'currentRangesOnly': true,
      });

  /// Uses the same progressive representation and byte cache as playback.
  ///
  /// [wifiOnlyIfIdle] skips the request while the worker is busy or the
  /// active route is not unmetered Wi-Fi.
  static Future<MusicOpeningState> warmMusicOpening({
    required String uri,
    required Map<String, dynamic> playbackCache,
    Map<String, String>? headers,
    required int requestId,
    bool cacheOnly = false,
    bool wifiOnlyIfIdle = false,
  }) =>
      _opening('warmMusicOpening', {
        'uri': uri,
        'playbackCache': playbackCache,
        'headers': headers,
        'requestId': requestId,
        'cacheOnly': cacheOnly,
        if (wifiOnlyIfIdle) 'wifiOnlyIfIdle': true,
      });

  /// Prepare the player's bounded opening on idle, unmetered Wi-Fi. A completed
  /// read returns up to 64 KiB for audio recognition. Declined or cancelled
  /// work returns null. Transport errors retain the preparation error codes.
  static Future<Uint8List?> probeMusicOpening({
    required String uri,
    required Map<String, dynamic> playbackCache,
    Map<String, String>? headers,
    required int requestId,
  }) async {
    if (!supported) return null;
    try {
      return await _channel.invokeMethod<Uint8List>('probeMusicOpening', {
        'uri': uri,
        'playbackCache': playbackCache,
        'headers': headers,
        'requestId': requestId,
      });
    } on MissingPluginException {
      return null;
    }
  }

  /// Prepare a one-use in-memory response from an already approved companion.
  static Future<Uint8List?> probeCompanionMusicOpening({
    required String uri,
    required Map<String, Object?> playbackCache,
    required Map<String, Object?> mediaCompanions,
    required int requestId,
  }) async {
    if (!supported) return null;
    try {
      return await _channel
          .invokeMethod<Uint8List>('probeCompanionMusicOpening', {
        'uri': uri,
        'playbackCache': playbackCache,
        'mediaCompanions': mediaCompanions,
        'requestId': requestId,
      });
    } on MissingPluginException {
      return null;
    }
  }

  static Future<void> cancelMusicOpening(int requestId) async {
    if (!supported) return;
    try {
      await _channel
          .invokeMethod<void>('cancelMusicOpening', {'requestId': requestId});
    } on MissingPluginException {
      // This engine has no native prefetch worker.
    }
  }

  static Future<bool> pausedPlaybackNetworkAllowed() async {
    if (!supported) return false;
    try {
      return await _channel
              .invokeMethod<bool>('pausedPlaybackNetworkAllowed') ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Reserves the process-wide Android paused-decoder transport on unmetered Wi-Fi.
  static Future<String?> beginPausedPlayback({
    required String uri,
    required Map<String, Object?> playbackCache,
    required bool music,
    Map<String, Object?>? mediaCompanions,
    Set<String>? mediaUris,
  }) async {
    if (!supported) return null;
    try {
      return await _channel.invokeMethod<String>('beginPausedPlayback', {
        'uri': uri,
        'playbackCache': playbackCache,
        'music': music,
        if (mediaCompanions != null) 'mediaCompanions': mediaCompanions,
        if (mediaUris != null) 'mediaUris': mediaUris.toList(),
      });
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Stops speculative reads and retains the paused decoder for a bounded hold.
  static Future<bool> markPausedPlaybackReady(String token) async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('markPausedPlaybackReady', {
            'token': token,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<bool> promotePausedPlayback(String token) async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('promotePausedPlayback', {
            'token': token,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<void> cancelPausedPlayback(String token) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>('cancelPausedPlayback', {
        'token': token,
      });
    } on MissingPluginException {
      // This engine has no native paused decoder.
    }
  }

  static Future<List<Object?>> cachedMusicSongs(
      Map<String, Object?> owner) async {
    if (!supported) return const [];
    return await _channel.invokeListMethod<Object?>(
            'cachedMusicSongs', owner) ??
        const [];
  }

  /// Looks up a single verified public song in the current quality mode.
  static Future<Object?> cachedMusicForPlayback(
          Map<String, Object?> selection) async =>
      supported
          ? await _channel.invokeMethod<Object?>(
              'cachedMusicForPlayback', selection)
          : null;

  static Future<CachedMusicRemoval> removeCachedMusicSong(
      Map<String, Object?> selection) async {
    if (!supported) return CachedMusicRemoval.missing;
    final result =
        await _channel.invokeMethod<String>('removeCachedMusicSong', selection);
    return CachedMusicRemoval.values.byName(result ?? '');
  }

  /// Copies the exact cached Music selection to a private staging file.
  /// The caller owns cleanup of the returned file.
  static Future<String?> copyCachedMusicSong(
      Map<String, Object?> selection) async {
    if (!supported) return null;
    return _channel.invokeMethod<String>('copyCachedMusicSong', selection);
  }

  /// Deletes only an inactive profile's byte spans and invalidates its sources.
  /// Stop that profile's playback first; other profiles continue uninterrupted.
  static Future<void> removeProfile(String profileId) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>(
          'removePlaybackCacheProfile', {'profileId': profileId});
    } on MissingPluginException {
      // The host has no native playback cache.
    }
  }

  /// Call before profile/account changes. Invalidates readers, preserving bytes
  /// in their private namespaces for later use by the same owner.
  static Future<void> invalidate() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>('invalidatePlaybackCache');
    } on MissingPluginException {
      // A test host or non-plugin runtime has no native cache to invalidate.
    }
  }
}
