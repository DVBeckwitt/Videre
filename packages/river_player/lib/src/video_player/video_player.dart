// Copyright 2017 The Chromium Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Dart imports:
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:river_player/src/configuration/better_player_buffering_configuration.dart';
import 'package:river_player/src/video_player/video_player_platform_interface.dart';

final VideoPlayerPlatform _videoPlayerPlatform = VideoPlayerPlatform.instance
// This will clear all open videos on the platform when a full restart is
// performed.
  ..init();

/// Share the ordinary player's one-time platform initialization with views
/// that own their native texture directly.
VideoPlayerPlatform get initializedVideoPlayerPlatform => _videoPlayerPlatform;

/// The duration, current position, buffering state, error state and settings
/// of a [VideoPlayerController].
class VideoPlayerValue {
  /// Constructs a video with the given values. Only [duration] is required. The
  /// rest will initialize with default values when unset.
  VideoPlayerValue({
    required this.duration,
    this.size,
    this.position = const Duration(),
    this.absolutePosition,
    this.buffered = const <DurationRange>[],
    this.isPlaying = false,
    this.isLooping = false,
    this.isBuffering = false,
    this.volume = 1.0,
    this.speed = 1.0,
    this.pitch = 1.0,
    this.errorDescription,
    this.backendRetryable = false,
    this.networkTransportFailure = false,
    this.instanceRetryable = false,
    this.instanceRetryDisallowed = false,
    this.mediaOriginBlocked = false,
    this.nadekoMediaRefused = false,
    this.nerdVpnRateLimited = false,
    this.httpStatus,
    this.refusalStatus,
    this.isPip = false,
    this.isLiveStream = false,
  });

  /// Returns an instance with a `null` [Duration].
  VideoPlayerValue.uninitialized() : this(duration: null);

  /// Returns an instance with a `null` [Duration] and the given
  /// [errorDescription].
  VideoPlayerValue.erroneous(String errorDescription)
      : this(duration: null, errorDescription: errorDescription);

  /// The total duration of the video.
  ///
  /// Is null when [initialized] is false.
  final Duration? duration;

  /// The current playback position.
  final Duration position;

  /// The current absolute playback position.
  ///
  /// Is null when is not available.
  final DateTime? absolutePosition;

  /// The currently buffered ranges.
  final List<DurationRange> buffered;

  /// True if the video is playing. False if it's paused.
  final bool isPlaying;

  /// True if the video is looping.
  final bool isLooping;

  /// True if the video is currently buffering.
  final bool isBuffering;

  /// The current volume of the playback.
  final double volume;

  /// The current speed of the playback
  final double speed;

  /// Audio pitch factor, independent of playback speed (1.0 is unchanged).
  final double pitch;

  /// A description of the error if present.
  ///
  /// If [hasError] is false this is [null].
  final String? errorDescription;

  /// Whether the native error is a transient backend transport or gateway
  /// failure. Unknown errors and unsupported platforms default to false.
  final bool backendRetryable;

  /// Native network transport failure without an HTTP/auth refusal.
  final bool networkTransportFailure;

  /// Whether an eligible alternate instance may provide a working stream.
  final bool instanceRetryable;

  /// Whether an explicit transport refusal prevents trying another instance.
  final bool instanceRetryDisallowed;

  /// Whether a media redirect or child request left the selected origin.
  final bool mediaOriginBlocked;

  /// The native media response identified Nadeko's disabled endpoint.
  final bool nadekoMediaRefused;

  /// A NerdVPN media request received an explicit rate-limit response.
  final bool nerdVpnRateLimited;
  final int? httpStatus;
  final int? refusalStatus;

  /// The [size] of the currently loaded video.
  ///
  /// Is null when [initialized] is false.
  final Size? size;

  ///Is in Picture in Picture Mode
  final bool isPip;

  /// Is the video a live stream.
  final bool isLiveStream;

  /// Indicates whether or not the video has been loaded and is ready to play.
  bool get initialized => duration != null;

  /// Indicates whether or not the video is in an error state. If this is true
  /// [errorDescription] should have information about the problem.
  bool get hasError => errorDescription != null;

  /// Returns [size.width] / [size.height] when size is non-null, or `1.0.` when
  /// size is null or the aspect ratio would be less than or equal to 0.0.
  double get aspectRatio {
    if (size == null) {
      return 1.0;
    }
    final double aspectRatio = size!.width / size!.height;
    if (aspectRatio <= 0) {
      return 1.0;
    }
    return aspectRatio;
  }

  /// Returns a new instance that has the same values as this current instance,
  /// except for any overrides passed in as arguments to [copyWidth].
  VideoPlayerValue copyWith({
    Duration? duration,
    Size? size,
    Duration? position,
    DateTime? absolutePosition,
    List<DurationRange>? buffered,
    bool? isPlaying,
    bool? isLooping,
    bool? isBuffering,
    double? volume,
    String? errorDescription,
    bool? backendRetryable,
    bool? networkTransportFailure,
    bool? instanceRetryable,
    bool? instanceRetryDisallowed,
    bool? mediaOriginBlocked,
    bool? nadekoMediaRefused,
    bool? nerdVpnRateLimited,
    int? httpStatus,
    int? refusalStatus,
    double? speed,
    double? pitch,
    bool? isPip,
    bool? isLiveStream,
  }) {
    return VideoPlayerValue(
      duration: duration ?? this.duration,
      size: size ?? this.size,
      position: position ?? this.position,
      absolutePosition: absolutePosition ?? this.absolutePosition,
      buffered: buffered ?? this.buffered,
      isPlaying: isPlaying ?? this.isPlaying,
      isLooping: isLooping ?? this.isLooping,
      isBuffering: isBuffering ?? this.isBuffering,
      volume: volume ?? this.volume,
      speed: speed ?? this.speed,
      pitch: pitch ?? this.pitch,
      errorDescription: errorDescription ?? this.errorDescription,
      backendRetryable: backendRetryable ?? this.backendRetryable,
      networkTransportFailure:
          networkTransportFailure ?? this.networkTransportFailure,
      instanceRetryable: instanceRetryable ?? this.instanceRetryable,
      instanceRetryDisallowed:
          instanceRetryDisallowed ?? this.instanceRetryDisallowed,
      mediaOriginBlocked: mediaOriginBlocked ?? this.mediaOriginBlocked,
      nadekoMediaRefused: nadekoMediaRefused ?? this.nadekoMediaRefused,
      nerdVpnRateLimited: nerdVpnRateLimited ?? this.nerdVpnRateLimited,
      httpStatus: errorDescription != null ? httpStatus : this.httpStatus,
      refusalStatus:
          errorDescription != null ? refusalStatus : this.refusalStatus,
      isPip: isPip ?? this.isPip,
      isLiveStream: isLiveStream ?? this.isLiveStream,
    );
  }

  @override
  String toString() {
    // ignore: no_runtimetype_tostring
    return '$runtimeType('
        'duration: $duration, '
        'size: $size, '
        'position: $position, '
        'absolutePosition: $absolutePosition, '
        'buffered: [${buffered.join(', ')}], '
        'isPlaying: $isPlaying, '
        'isLooping: $isLooping, '
        'isBuffering: $isBuffering, '
        'volume: $volume, '
        'isLiveStream: $isLiveStream, '
        'errorDescription: $errorDescription)';
  }
}

/// Controls a platform video player, and provides updates when the state is
/// changing.
///
/// Instances must be initialized with initialize.
///
/// The video is displayed in a Flutter app by creating a [VideoPlayer] widget.
///
/// To reclaim the resources used by the player call [dispose].
///
/// After [dispose] all further calls are ignored.
class VideoPlayerController extends ValueNotifier<VideoPlayerValue> {
  final _nativePositions = StreamController<Duration>.broadcast();

  /// Only accepted platform position polls; excludes synthetic seek/UI updates.
  Stream<Duration> get nativePositionStream => _nativePositions.stream;
  final BetterPlayerBufferingConfiguration bufferingConfiguration;

  /// Constructs a [VideoPlayerController] and creates video controller on platform side.
  VideoPlayerController({
    this.bufferingConfiguration = const BetterPlayerBufferingConfiguration(),
    bool autoCreate = true,
    Future<int?>? preparedTexture,
  }) : super(VideoPlayerValue(duration: null)) {
    if (autoCreate) {
      _create(preparedTexture);
    }
  }

  final StreamController<VideoEvent> videoEventStreamController =
      StreamController.broadcast();
  final Completer<void> _creatingCompleter = Completer<void>();
  AsyncError? _creationError;
  int? _textureId;

  Timer? _timer;
  bool _isDisposed = false;
  double? _temporarySpeed;
  double? _speedBeforeBoost;
  Future<void>? _speedOperation;
  int _playPauseGeneration = 0;
  int _sourceGeneration = 0;
  bool _startupPlayRequested = false;
  int _seekRevision = 0;
  Completer<void>? _initializingCompleter;
  String? _activeSourceKey;
  StreamSubscription<dynamic>? _eventSubscription;

  bool get _created => _textureId != null;

  bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// A reused native decoder can retain its rate even when Dart resets it.
  bool get isFirstSource => _sourceGeneration == 1;

  Duration? _seekPosition;

  /// This is just exposed for testing. It shouldn't be used by anyone depending
  /// on the plugin.
  @visibleForTesting
  int? get textureId => _textureId;

  Future<void> _create(Future<int?>? preparedTexture) async {
    try {
      if (preparedTexture != null) _textureId = await preparedTexture;
      if (_isDisposed) return;
      _textureId ??= await _videoPlayerPlatform.create(
        bufferingConfiguration: bufferingConfiguration,
      );
      if (_textureId == null) throw StateError('Player creation failed');
    } catch (error, stack) {
      // Creation can finish before the first source is supplied. Surface the
      // failure to that source and always unblock disposal.
      _creationError = AsyncError(error, stack);
      return;
    } finally {
      _creatingCompleter.complete();
    }
    if (_isDisposed) return;

    // Fresh Media3 players already have these defaults. Preserve any changes
    // requested while the native texture was being allocated.
    if (!_android || value.isLooping) unawaited(_applyLooping());
    if (!_android || value.volume != 1) unawaited(_applyVolume());

    void errorListener(Object object) {
      if (_isDisposed) return;
      final VideoPlayerValue failed;
      if (object is PlatformException) {
        final PlatformException e = object;
        final details = e.details;
        final sourceKey = details is Map ? details['key'] : null;
        if (sourceKey != null && sourceKey != _activeSourceKey) return;
        final positionMs = details is Map ? details['positionMs'] : null;
        // The failure can arrive before the next position poll. Preserve the
        // latest playhead from this load without accepting a decoder reset.
        final position = sourceKey != null &&
                value.initialized &&
                !value.isLiveStream &&
                positionMs is int &&
                positionMs >= value.position.inMilliseconds
            ? Duration(milliseconds: positionMs)
            : null;
        failed = value.copyWith(
          position: position,
          errorDescription: e.message ?? e.code,
          httpStatus: details is Map && details['httpStatus'] is int
              ? details['httpStatus'] as int
              : null,
          refusalStatus: details is Map && details['refusalStatus'] is int
              ? details['refusalStatus'] as int
              : null,
          backendRetryable:
              details is Map && details['backendRetryable'] == true,
          networkTransportFailure:
              details is Map && details['networkTransportFailure'] == true,
          instanceRetryable:
              details is Map && details['instanceRetryable'] == true,
          instanceRetryDisallowed:
              details is Map && details['instanceRetryDisallowed'] == true,
          mediaOriginBlocked:
              details is Map && details['mediaOriginBlocked'] == true,
          nadekoMediaRefused:
              details is Map && details['nadekoMediaRefused'] == true,
          nerdVpnRateLimited:
              details is Map && details['nerdVpnRateLimited'] == true,
        );
      } else {
        failed = value.copyWith(
          errorDescription: object.toString(),
          backendRetryable: false,
          networkTransportFailure: false,
          instanceRetryable: false,
          instanceRetryDisallowed: false,
          mediaOriginBlocked: false,
          nadekoMediaRefused: false,
          nerdVpnRateLimited: false,
        );
      }
      _timer?.cancel();
      final initializing = _initializingCompleter;
      if (initializing != null && !initializing.isCompleted) {
        initializing.completeError(object);
      }
      value = failed;
    }

    void eventListener(VideoEvent event) {
      if (_isDisposed || (event.key != null && event.key != _activeSourceKey)) {
        return;
      }
      if (event.eventType == VideoEventType.nativePause && event.key == null) {
        return;
      }
      final initializing = _initializingCompleter;
      if (event.eventType == VideoEventType.initialized &&
          (initializing == null || initializing.isCompleted)) {
        return;
      }
      if (event.eventType == VideoEventType.completed &&
          event.key != null &&
          !value.initialized) {
        if (initializing != null && !initializing.isCompleted) {
          errorListener(PlatformException(
              code: 'VideoError',
              message: 'The video ended before it was ready.',
              details: {'key': event.key}));
        }
        return;
      }
      videoEventStreamController.add(event);

      switch (event.eventType) {
        case VideoEventType.initialized:
          debugPrint(
              "Event player controller ${event.duration} ${event.isLiveStream}");
          final startedEarly =
              event.key != null && event.startedEarly && _startupPlayRequested;
          value = value.copyWith(
              isPlaying: startedEarly ? true : null,
              duration: event.duration,
              size: event.size,
              position: event.position,
              isLiveStream: event.isLiveStream);
          if (_isDisposed || initializing!.isCompleted) return;
          initializing.complete();
          // Media3 starts paused. A reused decoder can still be playing the
          // previous item and must receive the new source's explicit state.
          if (startedEarly) {
            _startPositionPolling(fastStart: true);
          } else if (!_android ||
              !isFirstSource ||
              _playPauseGeneration != 0 ||
              value.isPlaying) {
            unawaited(_applyPlayPause());
          }
          break;
        case VideoEventType.completed:
          _timer?.cancel();
          value = value.copyWith(isPlaying: false, position: value.duration);
          break;
        case VideoEventType.bufferingUpdate:
          value = value.copyWith(buffered: event.buffered);
          break;
        case VideoEventType.bufferingStart:
          value = value.copyWith(isBuffering: true);
          break;
        case VideoEventType.bufferingEnd:
          if (value.isBuffering) {
            value = value.copyWith(isBuffering: false);
          }
          break;

        case VideoEventType.play:
          play();
          break;
        case VideoEventType.pause:
          pause();
          break;
        case VideoEventType.nativePause:
          _startupPlayRequested = false;
          // The system already paused this source. Do not send a second
          // transport command or let a pending seek restart playback.
          _playPauseGeneration++;
          _timer?.cancel();
          value = value.copyWith(isPlaying: false, position: event.position);
          break;
        case VideoEventType.seek:
          seekTo(event.position);
          break;
        case VideoEventType.pipStart:
          value = value.copyWith(isPip: true);
          break;
        case VideoEventType.pipStop:
          value = value.copyWith(isPip: false);
          break;
        case VideoEventType.unknown:
          break;
      }
    }

    _eventSubscription = _videoPlayerPlatform
        .videoEventsFor(_textureId)
        .listen(eventListener, onError: errorListener);
  }

  /// Set data source for playing a video from an asset.
  ///
  /// The name of the asset is given by the [dataSource] argument and must not be
  /// null. The [package] argument must be non-null when the asset comes from a
  /// package and null otherwise.
  Future<void> setAssetDataSource(
    String dataSource, {
    String? package,
    bool? showNotification,
    String? title,
    String? author,
    String? imageUrl,
    String? notificationChannelName,
    Duration? overriddenDuration,
    String? activityName,
  }) {
    return _setDataSource(
      DataSource(
        sourceType: DataSourceType.asset,
        loadId: _sourceGeneration + 1,
        asset: dataSource,
        package: package,
        showNotification: showNotification,
        title: title,
        author: author,
        imageUrl: imageUrl,
        notificationChannelName: notificationChannelName,
        overriddenDuration: overriddenDuration,
        activityName: activityName,
      ),
    );
  }

  /// Set data source for playing a video from obtained from
  /// the network.
  ///
  /// The URI for the video is given by the [dataSource] argument and must not be
  /// null.
  /// **Android only**: The [formatHint] option allows the caller to override
  /// the video format detection code.
  /// Set [retryDashTrack] when retrying the same managed DASH load to retain
  /// its current native track constraints.
  /// [canStartPlayback] admits early playback as a fresh Android VOD is
  /// dispatched. Supply it only if the caller can withdraw startup on a
  /// transport or selection change and all initial playback settings are set.
  /// ClearKey DRM only supported on Android.
  Future<void> setNetworkDataSource(
    String dataSource, {
    VoidCallback? onSourceDispatched,
    bool Function()? canStartPlayback,
    VideoFormat? formatHint,
    String? inlineDashManifest,
    bool liveStream = false,
    Duration? initialPosition,
    int? initialDashHeight,
    bool retryDashTrack = false,
    bool fastDashStartupFallback = false,
    String? pausedPlaybackToken,
    bool adoptPaused = false,
    Map<String, String?>? headers,
    bool useCache = false,
    int? maxCacheSize,
    int? maxCacheFileSize,
    String? cacheKey,
    Map<String, Object?>? playbackCache,
    Map<String, Object?>? mediaCompanions,
    bool? showNotification,
    String? title,
    String? author,
    String? imageUrl,
    String? notificationChannelName,
    Duration? overriddenDuration,
    String? licenseUrl,
    String? certificateUrl,
    Map<String, String>? drmHeaders,
    String? activityName,
    String? clearKey,
    String? videoExtension,
  }) {
    final expectedGeneration = _sourceGeneration + 1;
    final transportRevision = _playPauseGeneration;
    final source = DataSource(
      sourceType: DataSourceType.network,
      pausedPlaybackToken: pausedPlaybackToken,
      adoptPaused: adoptPaused,
      canStartPlayback: canStartPlayback == null || pausedPlaybackToken != null
          ? null
          : () => _startupPlayRequested = _android &&
              !_isDisposed &&
              expectedGeneration == 1 &&
              expectedGeneration == _sourceGeneration &&
              transportRevision == _playPauseGeneration &&
              canStartPlayback(),
      uri: dataSource,
      formatHint: formatHint,
      inlineDashManifest: inlineDashManifest,
      liveStream: liveStream,
      initialPosition: initialPosition,
      initialDashHeight: initialDashHeight,
      retryDashTrackFromLoadId: retryDashTrack && initialDashHeight != null
          ? _sourceGeneration
          : null,
      fastDashStartupFallback: fastDashStartupFallback,
      loadId: adoptPaused ? _sourceGeneration : expectedGeneration,
      headers: headers,
      useCache: useCache,
      maxCacheSize: maxCacheSize,
      maxCacheFileSize: maxCacheFileSize,
      cacheKey: cacheKey,
      playbackCache: playbackCache,
      mediaCompanions: mediaCompanions,
      showNotification: showNotification,
      title: title,
      author: author,
      imageUrl: imageUrl,
      notificationChannelName: notificationChannelName,
      overriddenDuration: overriddenDuration,
      licenseUrl: licenseUrl,
      certificateUrl: certificateUrl,
      drmHeaders: drmHeaders,
      activityName: activityName,
      clearKey: clearKey,
      videoExtension: videoExtension,
    );
    if (adoptPaused) {
      if (!_android ||
          _isDisposed ||
          !_created ||
          !value.initialized ||
          value.hasError ||
          _activeSourceKey != source.key) {
        throw StateError('The paused video is unavailable');
      }
      // Keep the source generation, current position and native texture.
      return _videoPlayerPlatform.setDataSource(_textureId, source);
    }
    return _setDataSource(source, onSourceDispatched: onSourceDispatched);
  }

  /// A progressive publisher enclosure, streamed or downloaded, with its
  /// own Android audio focus.
  Future<void> setPodcastDataSource(String url) => _setDataSource(DataSource(
        sourceType: Uri.parse(url).scheme == 'file'
            ? DataSourceType.file
            : DataSourceType.network,
        uri: url,
        formatHint: VideoFormat.other,
        podcast: true,
        loadId: _sourceGeneration + 1,
      ));

  /// Set data source for playing a video from a file.
  ///
  /// This will load the file from the file-URI given by:
  /// `'file://${file.path}'`.
  Future<void> setFileDataSource(File file,
      {bool? showNotification,
      String? title,
      String? author,
      String? imageUrl,
      String? notificationChannelName,
      Duration? overriddenDuration,
      String? activityName,
      String? clearKey}) {
    return _setDataSource(
      DataSource(
          sourceType: DataSourceType.file,
          loadId: _sourceGeneration + 1,
          uri: !kIsWeb && defaultTargetPlatform == TargetPlatform.linux
              ? file.absolute.uri.toString()
              : 'file://${file.path}',
          showNotification: showNotification,
          title: title,
          author: author,
          imageUrl: imageUrl,
          notificationChannelName: notificationChannelName,
          overriddenDuration: overriddenDuration,
          activityName: activityName,
          clearKey: clearKey),
    );
  }

  Future<void> _setDataSource(DataSource dataSourceDescription,
      {VoidCallback? onSourceDispatched}) async {
    if (_isDisposed) {
      return;
    }

    cancelPendingStartupPlay();
    final sourceGeneration = ++_sourceGeneration;
    _temporarySpeed = null;
    _speedBeforeBoost = null;
    final previousInitialization = _initializingCompleter;
    if (previousInitialization != null && !previousInitialization.isCompleted) {
      previousInitialization.complete();
    }
    _initializingCompleter = null;
    _activeSourceKey = dataSourceDescription.key;
    _timer?.cancel();
    _seekPosition = null;

    value = VideoPlayerValue(
      duration: null,
      isLooping: value.isLooping,
      volume: value.volume,
      pitch: value.pitch,
    );

    if (!_creatingCompleter.isCompleted) await _creatingCompleter.future;
    if (_isDisposed || sourceGeneration != _sourceGeneration) return;
    final failure = _creationError;
    if (failure != null) {
      Error.throwWithStackTrace(failure.error, failure.stackTrace);
    }

    final initializing = Completer<void>();
    _initializingCompleter = initializing;
    try {
      final ready = Future.wait([
        VideoPlayerPlatform.instance
            .setDataSource(_textureId, dataSourceDescription),
        initializing.future,
      ], eagerError: true);
      onSourceDispatched?.call();
      await ready;
    } finally {
      if (identical(_initializingCompleter, initializing)) {
        _initializingCompleter = null;
      }
    }
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    await _creatingCompleter.future;
    final initializing = _initializingCompleter;
    if (initializing != null && !initializing.isCompleted) {
      initializing.complete();
    }
    value = VideoPlayerValue.uninitialized();
    _timer?.cancel();
    await _eventSubscription?.cancel();
    if (_created) await _videoPlayerPlatform.dispose(_textureId);
    videoEventStreamController.close();
    await _nativePositions.close();
    super.dispose();
  }

  /// Starts playing the video.
  ///
  /// This method returns a future that completes as soon as the "play" command
  /// has been sent to the platform, not when playback itself is totally
  /// finished.
  Future<void> play() async {
    _playPauseGeneration++;
    final alreadyStarted = _startupPlayRequested && value.isPlaying;
    _startupPlayRequested = false;
    if (alreadyStarted) return;
    value = value.copyWith(isPlaying: true);
    await _applyPlayPause();
  }

  /// Sets whether or not the video should loop after playing once. See also
  /// [VideoPlayerValue.isLooping].
  Future<void> setLooping(bool looping) async {
    value = value.copyWith(isLooping: looping);
    await _applyLooping();
  }

  /// Pauses the video.
  Future<void> pause() async {
    _startupPlayRequested = false;
    _playPauseGeneration++;
    value = value.copyWith(isPlaying: false);
    await _applyPlayPause();
  }

  /// Withdraw an armed startup while leaving the caller's play intent intact.
  void cancelPendingStartupPlay() {
    if (_startupPlayRequested) unawaited(pause());
  }

  /// Keeps the forward play intent while the native clock runs backward.
  Future<bool> startReversePlayback(double rate,
      {required bool playAudio}) async {
    if (!_created || _isDisposed || !value.isPlaying) return false;
    ++_seekRevision;
    _seekPosition = null;
    return _videoPlayerPlatform.startReversePlayback(_textureId, rate,
        playAudio: playAudio);
  }

  Future<Duration?> stopReversePlayback(
      {required bool resume, bool commitTarget = true}) async {
    if (!_created || _isDisposed) return null;
    final sourceGeneration = _sourceGeneration;
    final seekRevision = ++_seekRevision;
    final position = await _videoPlayerPlatform.stopReversePlayback(_textureId,
        resume: resume, commitTarget: commitTarget);
    if (_isDisposed ||
        sourceGeneration != _sourceGeneration ||
        seekRevision != _seekRevision) {
      return null;
    }
    if (position != null) _updatePosition(position);
    return position;
  }

  Future<void> _applyLooping() async {
    if (!_created || _isDisposed) {
      return;
    }
    await _videoPlayerPlatform.setLooping(_textureId, value.isLooping);
  }

  Future<void> _applyPlayPause() async {
    if (!_created || _isDisposed) {
      return;
    }
    _timer?.cancel();
    if (value.isPlaying) {
      await _videoPlayerPlatform.play(_textureId);
      if (_isDisposed || value.hasError || !value.isPlaying) return;
      _startPositionPolling();
    } else {
      await _videoPlayerPlatform.pause(_textureId);
    }
  }

  void _startPositionPolling({bool fastStart = false}) {
    // A pause/dispose or another play can finish while the platform command
    // is pending. Keep only one poller for the current playback state.
    _timer?.cancel();
    final startPosition = value.position;
    var polling = false;
    _timer = Timer.periodic(
      Duration(milliseconds: fastStart ? 50 : 300),
      (Timer timer) async {
        if (_isDisposed) return;
        if (fastStart && timer.tick > 8) {
          _startPositionPolling();
          return;
        }
        if (polling) return;
        polling = true;
        final sourceGeneration = _sourceGeneration;
        final seekRevision = _seekRevision;
        final Duration? newPosition;
        final DateTime? newAbsolutePosition;
        try {
          newPosition = await position;
          newAbsolutePosition = fastStart ? null : await absolutePosition;
        } finally {
          polling = false;
        }
        // A sample started before a source change or seek belongs to the
        // previous position and must not update or release the new target.
        if (_isDisposed ||
            !timer.isActive ||
            value.hasError ||
            sourceGeneration != _sourceGeneration ||
            seekRevision != _seekRevision) {
          return;
        }
        _updatePosition(newPosition, absolutePosition: newAbsolutePosition);
        if (_seekPosition != null && newPosition != null) {
          final difference =
              newPosition.inMilliseconds - _seekPosition!.inMilliseconds;
          if (difference > 0) {
            _seekPosition = null;
          }
        }
        if (newPosition != null && _seekPosition == null && !_isDisposed) {
          _nativePositions.add(newPosition);
        }
        // An armed Android VOD is already playing when Ready arrives. Sample
        // its playhead promptly, then return to the steady polling cadence.
        if (fastStart &&
            timer.isActive &&
            newPosition != null &&
            newPosition > startPosition) {
          _startPositionPolling();
        }
      },
    );
  }

  Future<void> _applyVolume() async {
    if (!_created || _isDisposed) {
      return;
    }
    await _videoPlayerPlatform.setVolume(_textureId, value.volume);
  }

  Future<void> _queueSpeedChange(Future<void> Function(int) apply) async {
    final generation = _sourceGeneration;
    final previous = _speedOperation;
    final finished = Completer<void>();
    _speedOperation = finished.future;
    try {
      if (previous != null) await previous;
      if (!_isDisposed && generation == _sourceGeneration) {
        await apply(generation);
      }
    } finally {
      // A rejected operation still allows the next speed to reach the decoder.
      finished.complete();
      if (identical(_speedOperation, finished.future)) _speedOperation = null;
    }
  }

  /// The position in the current video.
  Future<Duration?> get position async {
    if (!value.initialized && _isDisposed) {
      return null;
    }
    return _videoPlayerPlatform.getPosition(_textureId);
  }

  /// The absolute position in the current video stream
  /// (i.e. EXT-X-PROGRAM-DATE-TIME in HLS).
  Future<DateTime?> get absolutePosition async {
    if (!value.initialized && _isDisposed) {
      return null;
    }
    return _videoPlayerPlatform.getAbsolutePosition(_textureId);
  }

  /// Sets the video's current timestamp to be at [moment]. The next
  /// time the video is played it will resume from the given [moment].
  ///
  /// If [moment] is outside of the video's full range it will be automatically
  /// and silently clamped.
  Future<void> seekTo(Duration? position) async {
    final duration = value.duration;
    if (_isDisposed ||
        position == null ||
        duration == null ||
        duration <= Duration.zero) {
      return;
    }
    final sourceGeneration = _sourceGeneration;
    final seekRevision = ++_seekRevision;
    _timer?.cancel();
    final shouldReplay =
        value.position.inMilliseconds >= duration.inMilliseconds &&
            position.inMilliseconds == 0;
    final playPauseGeneration = _playPauseGeneration;

    Duration positionToSeek = position;
    if (position > duration) {
      positionToSeek = duration;
    } else if (position < const Duration()) {
      positionToSeek = const Duration();
    }
    _seekPosition = positionToSeek;

    await _videoPlayerPlatform.seekTo(_textureId, positionToSeek);
    // A source change or newer seek owns the current position and play intent.
    // The previous native request may finish after either has been replaced.
    if (_isDisposed ||
        value.hasError ||
        sourceGeneration != _sourceGeneration ||
        seekRevision != _seekRevision) {
      return;
    }
    _updatePosition(position);

    // A pause or play requested while the native seek was pending wins over
    // the state at the start of the seek, including an explicit pause at the end.
    if (shouldReplay && playPauseGeneration == _playPauseGeneration) {
      value = value.copyWith(isPlaying: true);
    }
    await _applyPlayPause();
  }

  /// Sets the audio volume of [this].
  ///
  /// [volume] indicates a value between 0.0 (silent) and 1.0 (full volume) on a
  /// linear scale.
  Future<void> setVolume(double volume) async {
    value = value.copyWith(volume: volume.clamp(0.0, 1.0));
    await _applyVolume();
  }

  /// Changes the base rate after the decoder accepts it.
  Future<void> setSpeed(double speed) {
    if (!speed.isFinite || speed <= 0 || speed > 10) {
      throw ArgumentError.value(
          speed, 'speed', 'Must be positive and at most 10');
    }
    return _queueSpeedChange((generation) async {
      if (_created && _temporarySpeed == null) {
        await _videoPlayerPlatform.setSpeed(_textureId, speed);
      }
      if (!_isDisposed && generation == _sourceGeneration) {
        value = value.copyWith(speed: speed);
      }
    });
  }

  /// Overrides the decoder rate until cleared without changing [value].
  Future<void> setTemporarySpeed(double? speed) {
    if (speed != null && (!speed.isFinite || speed <= 0)) {
      throw ArgumentError.value(speed, 'speed', 'Must be positive and finite');
    }
    return _queueSpeedChange((generation) async {
      final previousBaseSpeed = _speedBeforeBoost;
      // Clearing the logical override lets the next ordinary choice reach the
      // decoder even when restoring the selected base speed fails.
      if (speed == null) {
        _temporarySpeed = null;
        _speedBeforeBoost = null;
      }
      try {
        if (_created) {
          await _videoPlayerPlatform.setSpeed(_textureId, speed ?? value.speed);
        }
      } catch (_) {
        if (speed == null &&
            previousBaseSpeed != null &&
            !_isDisposed &&
            generation == _sourceGeneration) {
          await _videoPlayerPlatform.setSpeed(_textureId, previousBaseSpeed);
          if (!_isDisposed && generation == _sourceGeneration) {
            value = value.copyWith(speed: previousBaseSpeed);
          }
        }
        rethrow;
      }
      if (!_isDisposed && generation == _sourceGeneration && speed != null) {
        _speedBeforeBoost ??= value.speed;
        _temporarySpeed = speed;
      }
    });
  }

  /// Changes audio pitch independently of playback speed. Android supports
  /// positive finite factors; a factor of 2.0 raises pitch by one octave.
  Future<void> setPitch(double pitch) async {
    if (!pitch.isFinite || pitch <= 0) {
      throw ArgumentError.value(pitch, 'pitch', 'Must be positive and finite');
    }
    if (_isDisposed) return;
    final previousPitch = value.pitch;
    value = value.copyWith(pitch: pitch);
    try {
      await _creatingCompleter.future;
      if (_isDisposed || !_created) return;
      await _videoPlayerPlatform.setPitch(_textureId, pitch);
    } catch (_) {
      if (!_isDisposed && value.pitch == pitch) {
        value = value.copyWith(pitch: previousPitch);
      }
      rethrow;
    }
  }

  /// Sets the video track parameters of [this]
  ///
  /// [width] specifies width of the selected track
  /// [height] specifies height of the selected track
  /// [bitrate] specifies bitrate of the selected track
  Future<void> setTrackParameters(int? width, int? height, int? bitrate) async {
    final sourceGeneration = _sourceGeneration;
    if (!_creatingCompleter.isCompleted) await _creatingCompleter.future;
    if (_isDisposed || !_created || sourceGeneration != _sourceGeneration)
      return;
    await _videoPlayerPlatform.setTrackParameters(
        _textureId, width, height, bitrate);
  }

  Future<List<int>?> getDashVideoHeights() async {
    final texture = _textureId;
    final key = _activeSourceKey;
    if (_isDisposed || texture == null || key == null) return null;
    try {
      final heights =
          await _videoPlayerPlatform.getDashVideoHeights(texture, key);
      return !_isDisposed && key == _activeSourceKey ? heights : null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<bool> selectDashVideoHeight(int height) async {
    final texture = _textureId;
    final key = _activeSourceKey;
    if (_isDisposed || texture == null || key == null) return false;
    final changed =
        await _videoPlayerPlatform.selectDashVideoHeight(texture, key, height);
    return changed && !_isDisposed && key == _activeSourceKey;
  }

  Future<void> enablePictureInPicture(
      {double? top, double? left, double? width, double? height}) async {
    await _videoPlayerPlatform.enablePictureInPicture(
        textureId, top, left, width, height);
  }

  Future<void> disablePictureInPicture() async {
    await _videoPlayerPlatform.disablePictureInPicture(textureId);
  }

  void _updatePosition(Duration? position, {DateTime? absolutePosition}) {
    value = value.copyWith(
        position: _seekPosition ?? position,
        absolutePosition: _seekPosition == null ? absolutePosition : null);
  }

  Future<bool?> isPictureInPictureSupported() async {
    if (_textureId == null) {
      return false;
    }
    return _videoPlayerPlatform.isPictureInPictureEnabled(_textureId);
  }

  void refresh() {
    value = value.copyWith();
  }

  Future<Map<Object?, Object?>?> getSelectedAudioTrack() =>
      _videoPlayerPlatform.getSelectedAudioTrack(_textureId);

  Future<bool> setAudioTrack(String? name, int? index,
      {String? adaptationSetId, String? language, bool isDash = false}) {
    return _videoPlayerPlatform.confirmAudioTrack(_textureId, name, index,
        adaptationSetId: adaptationSetId, language: language, isDash: isDash);
  }

  void setMixWithOthers(bool mixWithOthers) {
    _videoPlayerPlatform.setMixWithOthers(_textureId, mixWithOthers);
  }

  static Future clearCache() async {
    return _videoPlayerPlatform.clearCache();
  }

  static Future preCache(DataSource dataSource, int preCacheSize) async {
    return _videoPlayerPlatform.preCache(dataSource, preCacheSize);
  }

  static Future stopPreCache(String url, String? cacheKey) async {
    return _videoPlayerPlatform.stopPreCache(url, cacheKey);
  }
}

/// Widget that displays the video controlled by [controller].
class VideoPlayer extends StatefulWidget {
  /// Uses the given [controller] for all video rendered in this widget.
  const VideoPlayer(this.controller, {Key? key}) : super(key: key);

  /// The [VideoPlayerController] responsible for the video being rendered in
  /// this widget.
  final VideoPlayerController? controller;

  @override
  _VideoPlayerState createState() => _VideoPlayerState();
}

class _VideoPlayerState extends State<VideoPlayer> {
  _VideoPlayerState() {
    _listener = () {
      final int? newTextureId = widget.controller!.textureId;
      if (newTextureId != _textureId) {
        setState(() {
          _textureId = newTextureId;
        });
      }
    };
  }

  late VoidCallback _listener;
  int? _textureId;

  @override
  void initState() {
    super.initState();
    _textureId = widget.controller!.textureId;
    // Need to listen for initialization events since the actual texture ID
    // becomes available after asynchronous initialization finishes.
    widget.controller!.addListener(_listener);
  }

  @override
  void didUpdateWidget(VideoPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    oldWidget.controller!.removeListener(_listener);
    _textureId = widget.controller!.textureId;
    widget.controller!.addListener(_listener);
  }

  @override
  void deactivate() {
    super.deactivate();
    widget.controller!.removeListener(_listener);
  }

  @override
  Widget build(BuildContext context) {
    return _textureId == null
        ? Container()
        : _videoPlayerPlatform.buildView(_textureId);
  }
}

/// Used to configure the [VideoProgressIndicator] widget's colors for how it
/// describes the video's status.
///
/// The widget uses default colors that are customizeable through this class.
class VideoProgressColors {
  /// Any property can be set to any color. They each have defaults.
  ///
  /// [playedColor] defaults to red at 70% opacity. This fills up a portion of
  /// the [VideoProgressIndicator] to represent how much of the video has played
  /// so far.
  ///
  /// [bufferedColor] defaults to blue at 20% opacity. This fills up a portion
  /// of [VideoProgressIndicator] to represent how much of the video has
  /// buffered so far.
  ///
  /// [backgroundColor] defaults to gray at 50% opacity. This is the background
  /// color behind both [playedColor] and [bufferedColor] to denote the total
  /// size of the video compared to either of those values.
  VideoProgressColors({
    this.playedColor = const Color.fromRGBO(255, 0, 0, 0.7),
    this.bufferedColor = const Color.fromRGBO(50, 50, 200, 0.2),
    this.backgroundColor = const Color.fromRGBO(200, 200, 200, 0.5),
  });

  /// [playedColor] defaults to red at 70% opacity. This fills up a portion of
  /// the [VideoProgressIndicator] to represent how much of the video has played
  /// so far.
  final Color playedColor;

  /// [bufferedColor] defaults to blue at 20% opacity. This fills up a portion
  /// of [VideoProgressIndicator] to represent how much of the video has
  /// buffered so far.
  final Color bufferedColor;

  /// [backgroundColor] defaults to gray at 50% opacity. This is the background
  /// color behind both [playedColor] and [bufferedColor] to denote the total
  /// size of the video compared to either of those values.
  final Color backgroundColor;
}

class _VideoScrubber extends StatefulWidget {
  const _VideoScrubber({
    required this.child,
    required this.controller,
  });

  final Widget child;
  final VideoPlayerController controller;

  @override
  _VideoScrubberState createState() => _VideoScrubberState();
}

class _VideoScrubberState extends State<_VideoScrubber> {
  bool _controllerWasPlaying = false;

  VideoPlayerController get controller => widget.controller;

  @override
  Widget build(BuildContext context) {
    void seekToRelativePosition(Offset globalPosition) {
      final RenderObject? renderObject = context.findRenderObject();
      if (renderObject != null) {
        final RenderBox box = renderObject as RenderBox;
        final Offset tapPos = box.globalToLocal(globalPosition);
        final double relative = tapPos.dx / box.size.width;
        final Duration position = controller.value.duration! * relative;
        controller.seekTo(position);
      }
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: (DragStartDetails details) {
        if (!controller.value.initialized) {
          return;
        }
        _controllerWasPlaying = controller.value.isPlaying;
        if (_controllerWasPlaying) {
          controller.pause();
        }
      },
      onHorizontalDragUpdate: (DragUpdateDetails details) {
        if (!controller.value.initialized) {
          return;
        }
        seekToRelativePosition(details.globalPosition);
      },
      onHorizontalDragEnd: (DragEndDetails details) {
        if (_controllerWasPlaying) {
          controller.play();
        }
      },
      onTapDown: (TapDownDetails details) {
        if (!controller.value.initialized) {
          return;
        }
        seekToRelativePosition(details.globalPosition);
      },
      child: widget.child,
    );
  }
}

/// Displays the play/buffering status of the video controlled by [controller].
///
/// If [allowScrubbing] is true, this widget will detect taps and drags and
/// seek the video accordingly.
///
/// [padding] allows to specify some extra padding around the progress indicator
/// that will also detect the gestures.
class VideoProgressIndicator extends StatefulWidget {
  /// Construct an instance that displays the play/buffering status of the video
  /// controlled by [controller].
  ///
  /// Defaults will be used for everything except [controller] if they're not
  /// provided. [allowScrubbing] defaults to false, and [padding] will default
  /// to `top: 5.0`.
  VideoProgressIndicator(
    this.controller, {
    VideoProgressColors? colors,
    this.allowScrubbing,
    this.padding = const EdgeInsets.only(top: 5.0),
    Key? key,
  })  : colors = colors ?? VideoProgressColors(),
        super(key: key);

  /// The [VideoPlayerController] that actually associates a video with this
  /// widget.
  final VideoPlayerController controller;

  /// The default colors used throughout the indicator.
  ///
  /// See [VideoProgressColors] for default values.
  final VideoProgressColors colors;

  /// When true, the widget will detect touch input and try to seek the video
  /// accordingly. The widget ignores such input when false.
  ///
  /// Defaults to false.
  final bool? allowScrubbing;

  /// This allows for visual padding around the progress indicator that can
  /// still detect gestures via [allowScrubbing].
  ///
  /// Defaults to `top: 5.0`.
  final EdgeInsets padding;

  @override
  _VideoProgressIndicatorState createState() => _VideoProgressIndicatorState();
}

class _VideoProgressIndicatorState extends State<VideoProgressIndicator> {
  _VideoProgressIndicatorState() {
    listener = () {
      if (!mounted) {
        return;
      }
      setState(() {});
    };
  }

  late VoidCallback listener;

  VideoPlayerController get controller => widget.controller;

  VideoProgressColors get colors => widget.colors;

  @override
  void initState() {
    super.initState();
    controller.addListener(listener);
  }

  @override
  void deactivate() {
    controller.removeListener(listener);
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    Widget progressIndicator;
    if (controller.value.initialized) {
      final int duration = controller.value.duration!.inMilliseconds;
      final int position = controller.value.position.inMilliseconds;

      int maxBuffering = 0;
      for (final DurationRange range in controller.value.buffered) {
        final int end = range.end.inMilliseconds;
        if (end > maxBuffering) {
          maxBuffering = end;
        }
      }

      progressIndicator = Stack(
        fit: StackFit.passthrough,
        children: <Widget>[
          LinearProgressIndicator(
            value: maxBuffering / duration,
            valueColor: AlwaysStoppedAnimation<Color>(colors.bufferedColor),
            backgroundColor: colors.backgroundColor,
          ),
          LinearProgressIndicator(
            value: position / duration,
            valueColor: AlwaysStoppedAnimation<Color>(colors.playedColor),
            backgroundColor: Colors.transparent,
          ),
        ],
      );
    } else {
      progressIndicator = LinearProgressIndicator(
        valueColor: AlwaysStoppedAnimation<Color>(colors.playedColor),
        backgroundColor: colors.backgroundColor,
      );
    }
    final Widget paddedProgressIndicator = Padding(
      padding: widget.padding,
      child: progressIndicator,
    );
    if (widget.allowScrubbing!) {
      return _VideoScrubber(
        controller: controller,
        child: paddedProgressIndicator,
      );
    } else {
      return paddedProgressIndicator;
    }
  }
}

/// Widget for displaying closed captions on top of a video.
///
/// If [text] is null, this widget will not display anything.
///
/// If [textStyle] is supplied, it will be used to style the text in the closed
/// caption.
///
/// Note: in order to have closed captions, you need to specify a
/// [VideoPlayerController.closedCaptionFile].
///
/// Usage:
///
/// ```dart
/// Stack(children: <Widget>[
///   VideoPlayer(_controller),
///   ClosedCaption(text: _controller.value.caption.text),
/// ]),
/// ```
class ClosedCaption extends StatelessWidget {
  /// Creates a a new closed caption, designed to be used with
  /// [VideoPlayerValue.caption].
  ///
  /// If [text] is null, nothing will be displayed.
  const ClosedCaption({Key? key, this.text, this.textStyle}) : super(key: key);

  /// The text that will be shown in the closed caption, or null if no caption
  /// should be shown.
  final String? text;

  /// Specifies how the text in the closed caption should look.
  ///
  /// If null, defaults to [DefaultTextStyle.of(context).style] with size 36
  /// font colored white.
  final TextStyle? textStyle;

  @override
  Widget build(BuildContext context) {
    final TextStyle effectiveTextStyle = textStyle ??
        DefaultTextStyle.of(context).style.copyWith(
              fontSize: 36.0,
              color: Colors.white,
            );

    if (text == null) {
      return const SizedBox.shrink();
    }

    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 24.0),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xB8000000),
            borderRadius: BorderRadius.circular(2.0),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2.0),
            child: Text(text!, style: effectiveTextStyle),
          ),
        ),
      ),
    );
  }
}
