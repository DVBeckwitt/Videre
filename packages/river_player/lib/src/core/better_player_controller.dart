import 'dart:async';
import 'dart:io';

import 'package:collection/collection.dart' show IterableExtension;
import 'package:flutter/foundation.dart'
    show TargetPlatform, ValueListenable, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:river_player/river_player.dart';
import 'package:river_player/src/configuration/better_player_controller_event.dart';
import 'package:river_player/src/core/better_player_utils.dart';
import 'package:river_player/src/dash/better_player_dash_utils.dart';
import 'package:river_player/src/subtitles/better_player_subtitle.dart';
import 'package:river_player/src/video_player/video_player.dart';

class _AndroidPlayerPreparation {
  final BetterPlayerBufferingConfiguration buffering;
  final Future<int?> texture;

  _AndroidPlayerPreparation(this.buffering) : texture = _create(buffering);

  static Future<int?> _create(
      BetterPlayerBufferingConfiguration buffering) async {
    try {
      return await initializedVideoPlayerPlatform.create(
          bufferingConfiguration: buffering);
    } catch (_) {
      // Preparation is optional. Let normal source setup try once on demand.
      return null;
    }
  }

  Future<void> dispose() async {
    final id = await texture;
    if (id != null) await initializedVideoPlayerPlatform.dispose(id);
  }
}

///Class used to control overall Better Player behavior. Main class to change
///state of Better Player.
class BetterPlayerController {
  static const String _durationParameter = "duration";
  static const String _progressParameter = "progress";
  static const String _bufferedParameter = "buffered";
  static const String _volumeParameter = "volume";
  static const String _speedParameter = "speed";
  static const String _dataSourceParameter = "dataSource";
  static const String _authorizationHeader = "Authorization";

  ///General configuration used in controller instance.
  final BetterPlayerConfiguration betterPlayerConfiguration;

  ///Playlist configuration used in controller instance.
  final BetterPlayerPlaylistConfiguration? betterPlayerPlaylistConfiguration;

  ///List of event listeners, which listen to events.
  final List<Function(BetterPlayerEvent)?> _eventListeners = [];

  ///List of files to delete once player disposes.
  final List<File> _tempFiles = [];

  ///Stream controller which emits stream when control visibility changes.
  final StreamController<bool> _controlsVisibilityStreamController =
      StreamController.broadcast();

  ///Instance of video player controller which is adapter used to communicate
  ///between flutter high level code and lower level native code.
  VideoPlayerController? videoPlayerController;
  _AndroidPlayerPreparation? _preparation;
  VideoPlayerController? _pausedSourceController;

  ///Controls configuration
  late BetterPlayerControlsConfiguration _betterPlayerControlsConfiguration;

  ///Controls configuration
  BetterPlayerControlsConfiguration get betterPlayerControlsConfiguration =>
      _betterPlayerControlsConfiguration;

  ///Expose all active eventListeners
  List<Function(BetterPlayerEvent)?> get eventListeners =>
      _eventListeners.sublist(1);

  /// Defines a event listener where video player events will be send.
  Function(BetterPlayerEvent)? get eventListener =>
      betterPlayerConfiguration.eventListener;

  ///Flag used to store full screen mode state.
  bool _isFullScreen = false;

  ///Flag used to store full screen mode state.
  bool get isFullScreen => _isFullScreen;

  ///Time when last progress event was sent
  int _lastPositionSelection = 0;

  ///Currently used data source in player.
  BetterPlayerDataSource? _betterPlayerDataSource;

  ///Currently used data source in player.
  BetterPlayerDataSource? get betterPlayerDataSource => _betterPlayerDataSource;

  ///List of BetterPlayerSubtitlesSources.
  final List<BetterPlayerSubtitlesSource> _betterPlayerSubtitlesSourceList = [];

  ///List of BetterPlayerSubtitlesSources.
  List<BetterPlayerSubtitlesSource> get betterPlayerSubtitlesSourceList =>
      _betterPlayerSubtitlesSourceList;
  BetterPlayerSubtitlesSource? _betterPlayerSubtitlesSource;
  int _subtitleLoadGeneration = 0;
  int _sourceGeneration = 0;
  int _seekRevision = 0;
  int? _initialDashHeight;

  ///Currently used subtitles source.
  BetterPlayerSubtitlesSource? get betterPlayerSubtitlesSource =>
      _betterPlayerSubtitlesSource;

  final _hasActiveSubtitleTrack = ValueNotifier(false);

  ///Changes when a subtitle track is enabled or disabled, independent of cues.
  ValueListenable<bool> get hasActiveSubtitleTrack => _hasActiveSubtitleTrack;

  final _subtitleFontSize = ValueNotifier<double?>(null);

  ValueListenable<double?> get subtitleFontSize => _subtitleFontSize;

  ///Resizes rendered captions without changing the active subtitle track.
  void setSubtitleFontSize(double size) {
    if (!_disposed && size.isFinite && size > 0) {
      _subtitleFontSize.value = size;
    }
  }

  final _subtitleControlInsets = ValueNotifier<EdgeInsets?>(null);

  ///The safe edges and occupied bottom area of a custom controls overlay.
  ValueListenable<EdgeInsets?> get subtitleControlInsets =>
      _subtitleControlInsets;

  ///Lets custom controls keep captions out of the area they actually occupy.
  void setSubtitleControlInsets(EdgeInsets? insets) {
    if (!_disposed) _subtitleControlInsets.value = insets;
  }

  final _subtitleOffset = ValueNotifier<Duration>(Duration.zero);

  ValueListenable<Duration> get subtitleOffset => _subtitleOffset;

  ///Shifts caption presentation. A positive offset shows captions later.
  void setSubtitleOffset(Duration offset) {
    if (!_disposed) {
      _subtitleOffset.value = offset;
    }
  }

  ///Subtitles lines for current data source.
  List<BetterPlayerSubtitle> subtitlesLines = [];

  ///List of tracks available for current data source. Used only for HLS / DASH.
  List<BetterPlayerAsmsTrack> _betterPlayerAsmsTracks = [];

  ///List of tracks available for current data source. Used only for HLS / DASH.
  List<BetterPlayerAsmsTrack> get betterPlayerAsmsTracks =>
      _betterPlayerAsmsTracks;

  ///Currently selected player track. Used only for HLS / DASH.
  BetterPlayerAsmsTrack? _betterPlayerAsmsTrack;

  ///Currently selected player track. Used only for HLS / DASH.
  BetterPlayerAsmsTrack? get betterPlayerAsmsTrack => _betterPlayerAsmsTrack;

  ///Timer for next video. Used in playlist.
  Timer? _nextVideoTimer;

  ///Time for next video.
  int? _nextVideoTime;

  ///Stream controller which emits next video time.
  final StreamController<int?> _nextVideoTimeStreamController =
      StreamController.broadcast();

  Stream<int?> get nextVideoTimeStream => _nextVideoTimeStreamController.stream;

  ///Has player been disposed.
  bool _disposed = false;

  ///Was player playing before automatic pause.
  bool? _wasPlayingBeforePause;

  ///Currently used translations
  BetterPlayerTranslations translations = BetterPlayerTranslations();

  ///Has current data source started
  bool _hasCurrentDataSourceStarted = false;

  ///Has current data source initialized
  bool _hasCurrentDataSourceInitialized = false;

  ///Stream which sends flag whenever visibility of controls changes
  Stream<bool> get controlsVisibilityStream =>
      _controlsVisibilityStreamController.stream;

  ///Current app lifecycle state.
  AppLifecycleState _appLifecycleState = AppLifecycleState.resumed;

  ///Flag which determines if controls (UI interface) is shown. When false,
  ///UI won't be shown (show only player surface).
  bool _controlsEnabled = true;

  ///Flag which determines if controls (UI interface) is shown. When false,
  ///UI won't be shown (show only player surface).
  bool get controlsEnabled => _controlsEnabled;

  ///Overridden aspect ratio which will be used instead of aspect ratio passed
  ///in configuration.
  double? _overriddenAspectRatio;

  ///Overridden fit which will be used instead of fit passed in configuration.
  BoxFit? _overriddenFit;

  ///Was Picture in Picture opened.
  bool _wasInPipMode = false;

  ///Was player in fullscreen before Picture in Picture opened.
  bool _wasInFullScreenBeforePiP = false;

  ///Was controls enabled before Picture in Picture opened.
  bool _wasControlsEnabledBeforePiP = false;

  ///GlobalKey of the BetterPlayer widget
  GlobalKey? _betterPlayerGlobalKey;

  ///Getter of the GlobalKey
  GlobalKey? get betterPlayerGlobalKey => _betterPlayerGlobalKey;

  ///StreamSubscription for VideoEvent listener
  StreamSubscription<VideoEvent>? _videoEventStreamSubscription;

  ///Are controls always visible
  bool _controlsAlwaysVisible = false;

  ///Are controls always visible
  bool get controlsAlwaysVisible => _controlsAlwaysVisible;

  ///List of all possible audio tracks returned from ASMS stream
  List<BetterPlayerAsmsAudioTrack>? _betterPlayerAsmsAudioTracks;

  ///List of all possible audio tracks returned from ASMS stream
  List<BetterPlayerAsmsAudioTrack>? get betterPlayerAsmsAudioTracks =>
      _betterPlayerAsmsAudioTracks;

  ///Selected ASMS audio track
  BetterPlayerAsmsAudioTrack? _betterPlayerAsmsAudioTrack;
  BetterPlayerAsmsAudioTrack? _pendingAudioTrack;
  Completer<bool>? _audioSelection;

  ///Selected ASMS audio track
  BetterPlayerAsmsAudioTrack? get betterPlayerAsmsAudioTrack =>
      _betterPlayerAsmsAudioTrack;

  ///Selected videoPlayerValue when error occurred.
  VideoPlayerValue? _videoPlayerValueOnError;

  ///Flag which holds information about player visibility
  bool _isPlayerVisible = true;

  final StreamController<BetterPlayerControllerEvent>
      _controllerEventStreamController = StreamController.broadcast();

  ///Stream of internal controller events. Shouldn't be used inside app. For
  ///normal events, use eventListener.
  Stream<BetterPlayerControllerEvent> get controllerEventStream =>
      _controllerEventStreamController.stream;

  ///Flag which determines whether are ASMS segments loading
  bool _asmsSegmentsLoading = false;

  ///List of loaded ASMS segments
  final List<String> _asmsSegmentsLoaded = [];

  ///Currently displayed [BetterPlayerSubtitle].
  BetterPlayerSubtitle? renderedSubtitle;

  BetterPlayerController(
    this.betterPlayerConfiguration, {
    this.betterPlayerPlaylistConfiguration,
    BetterPlayerDataSource? betterPlayerDataSource,
  }) {
    this._betterPlayerControlsConfiguration =
        betterPlayerConfiguration.controlsConfiguration;
    _eventListeners.add(eventListener);
    if (betterPlayerDataSource != null) {
      setupDataSource(betterPlayerDataSource);
    }
  }

  ///Get BetterPlayerController from context. Used in InheritedWidget.
  static BetterPlayerController of(BuildContext context) {
    final betterPLayerControllerProvider = context
        .dependOnInheritedWidgetOfExactType<BetterPlayerControllerProvider>()!;

    return betterPLayerControllerProvider.controller;
  }

  /// Reserve an empty Android player while the caller resolves a VOD source.
  /// No media or controller is attached until [setupDataSource]. Call the
  /// returned callback in a finally block to release an unused reservation.
  VoidCallback? prepareAndroidPlayer(BetterPlayerDataSource source) {
    if (_disposed ||
        videoPlayerController != null ||
        _pausedSourceController != null ||
        _preparation != null ||
        !_isAndroidNetworkVod(source)) {
      return null;
    }
    final pending = _AndroidPlayerPreparation(source.bufferingConfiguration);
    _preparation = pending;
    return () {
      if (!identical(_preparation, pending)) return;
      _preparation = null;
      unawaited(pending.dispose());
    };
  }

  /// Prepares an admitted Android VOD off-screen. The native call completes
  /// only after Media3 is ready and has rendered a first frame while paused.
  Future<bool> preparePausedSource(
    BetterPlayerDataSource source, {
    required String grant,
    Duration initialPosition = Duration.zero,
    int? initialDashHeight,
    void Function(String stage, String reason)? onStage,
  }) async {
    if (_disposed ||
        videoPlayerController != null ||
        _pausedSourceController != null ||
        _preparation != null ||
        !_eligiblePausedSource(source, grant)) {
      onStage?.call('riverPrepare', 'ineligible');
      return false;
    }
    final controller = VideoPlayerController(
        bufferingConfiguration: source.bufferingConfiguration);
    _pausedSourceController = controller;
    onStage?.call('riverPrepare', 'allocating');
    try {
      await _setNetworkSource(controller, source,
          onSourceDispatched: () => onStage?.call('riverPrepare', 'sourceSent'),
          pausedPlaybackToken: grant,
          initialPosition: initialPosition,
          initialDashHeight: initialDashHeight);
      final ready = identical(_pausedSourceController, controller) &&
          controller.value.initialized &&
          !controller.value.hasError;
      onStage?.call('riverPrepare', ready ? 'initialized' : 'retired');
      return ready;
    } catch (_) {
      onStage?.call('riverPrepare', 'bridgeFailed');
      if (identical(_pausedSourceController, controller)) {
        _discardPausedSource();
      }
      return false;
    }
  }

  /// Transfers an off-screen source to Watch. Native compares the selected
  /// source to the prepared one before lifting the paused preload limits.
  /// A successful transfer owns any subsequent playback failure, which can
  /// be read from [currentSourceInitializationEvent] by the selected player.
  Future<bool> adoptPausedSource(
    BetterPlayerDataSource source, {
    required String grant,
    Duration initialPosition = Duration.zero,
    int? initialDashHeight,
    bool fastDashStartupFallback = false,
    bool Function()? canAdopt,
    void Function(String stage, String reason)? onStage,
  }) async {
    final controller = _pausedSourceController;
    if (_disposed ||
        controller == null ||
        !controller.value.initialized ||
        controller.value.hasError ||
        !_eligiblePausedSource(source, grant) ||
        controller.bufferingConfiguration != source.bufferingConfiguration ||
        canAdopt?.call() == false) {
      onStage?.call('riverAdopt', 'ineligible');
      return false;
    }
    onStage?.call('riverAdopt', 'dispatched');
    try {
      await _setNetworkSource(controller, source,
          initialPosition: initialPosition,
          initialDashHeight: initialDashHeight,
          pausedPlaybackToken: grant,
          adoptPaused: true);
    } catch (_) {
      onStage?.call('riverAdopt', 'bridgeDeclined');
      return false;
    }
    if (_disposed ||
        !identical(_pausedSourceController, controller) ||
        canAdopt?.call() == false) {
      onStage?.call('riverAdopt', 'retired');
      return false;
    }
    _pausedSourceController = null;
    videoPlayerController = controller;
    controller.addListener(_onVideoPlayerChanged);
    await _setupActiveDataSource(source,
        initialPosition: initialPosition,
        initialDashHeight: initialDashHeight,
        fastDashStartupFallback: fastDashStartupFallback,
        adoptedPausedSource: true);
    if (_disposed ||
        !identical(videoPlayerController, controller) ||
        canAdopt?.call() == false) {
      onStage?.call('riverAdopt', 'retired');
      return false;
    }
    // Even when playback has failed, native already accepted this source.
    // Preserve its failure classification for the selected player's recovery.
    onStage?.call('riverAdopt',
        controller.value.hasError ? 'adoptedWithError' : 'adopted');
    return true;
  }

  bool _eligiblePausedSource(BetterPlayerDataSource source, String grant) =>
      grant.isNotEmpty &&
      _isAndroidNetworkVod(source) &&
      source.drmConfiguration == null &&
      (source.videoFormat == BetterPlayerVideoFormat.other ||
          (source.videoFormat == BetterPlayerVideoFormat.dash &&
              source.inlineDashManifest != null));

  void _discardPausedSource() {
    final controller = _pausedSourceController;
    _pausedSourceController = null;
    unawaited(controller?.dispose());
  }

  ///Sets up a new data source. An explicit [initialPosition], including zero,
  ///overrides the configured start position for this load. On Android, network
  ///VOD sources can prepare directly at that position.
  ///Set [initialDashHeight] to apply a height cap before Android prepares DASH.
  ///Zero selects Auto and clears the preceding source's video constraints.
  ///Enable [fastDashStartupFallback] when the caller has a compatible fallback
  ///source ready for a failed Android DASH startup.
  Future<void> setupDataSource(BetterPlayerDataSource betterPlayerDataSource,
      {Duration? initialPosition,
      int? initialDashHeight,
      bool fastDashStartupFallback = false,
      bool Function()? canStartPlayback,
      BetterPlayerAsmsAudioTrack? Function(List<BetterPlayerAsmsAudioTrack>)?
          initialAudioTrackSelector}) {
    _discardPausedSource();
    return _setupActiveDataSource(betterPlayerDataSource,
        initialPosition: initialPosition,
        initialDashHeight: initialDashHeight,
        fastDashStartupFallback: fastDashStartupFallback,
        canStartPlayback: canStartPlayback,
        initialAudioTrackSelector: initialAudioTrackSelector);
  }

  Future<void> _setupActiveDataSource(
      BetterPlayerDataSource betterPlayerDataSource,
      {Duration? initialPosition,
      int? initialDashHeight,
      bool fastDashStartupFallback = false,
      bool Function()? canStartPlayback,
      bool adoptedPausedSource = false,
      BetterPlayerAsmsAudioTrack? Function(List<BetterPlayerAsmsAudioTrack>)?
          initialAudioTrackSelector}) async {
    final sourceGeneration = ++_sourceGeneration;
    final dashHeight = _isAndroidNetworkVod(betterPlayerDataSource) &&
            betterPlayerDataSource.videoFormat == BetterPlayerVideoFormat.dash
        ? initialDashHeight
        : null;
    ++_subtitleLoadGeneration;
    _betterPlayerSubtitlesSource = null;
    _hasActiveSubtitleTrack.value = false;
    subtitlesLines.clear();
    _asmsSegmentsLoaded.clear();
    _asmsSegmentsLoading = false;
    postEvent(BetterPlayerEvent(BetterPlayerEventType.setupDataSource,
        parameters: <String, dynamic>{
          _dataSourceParameter: betterPlayerDataSource,
        }));
    _postControllerEvent(BetterPlayerControllerEvent.setupDataSource);
    _hasCurrentDataSourceStarted = false;
    _hasCurrentDataSourceInitialized = false;
    _betterPlayerDataSource = betterPlayerDataSource;
    _initialDashHeight = dashHeight;
    _betterPlayerSubtitlesSourceList.clear();

    ///Build videoPlayerController if null
    if (videoPlayerController == null) {
      final pending = _preparation;
      _preparation = null;
      final buffering = betterPlayerDataSource.bufferingConfiguration;
      final reuse = pending != null &&
          pending.buffering == buffering &&
          _isAndroidNetworkVod(betterPlayerDataSource);
      if (!reuse) unawaited(pending?.dispose());
      videoPlayerController = VideoPlayerController(
          bufferingConfiguration: buffering,
          preparedTexture: reuse ? pending.texture : null);
      videoPlayerController?.addListener(_onVideoPlayerChanged);
    }

    ///Clear asms tracks
    betterPlayerAsmsTracks.clear();
    if (dashHeight != null) {
      _betterPlayerAsmsTrack = dashHeight == 0
          ? BetterPlayerAsmsTrack.defaultTrack()
          : BetterPlayerAsmsTrack(
              null, 0x7fffffff, dashHeight, 0x7fffffff, null, null, null);
    }
    _betterPlayerAsmsAudioTracks = null;
    _betterPlayerAsmsAudioTrack = null;
    _pendingAudioTrack = null;
    _completeAudioSelection(false);

    ///Setup subtitles
    final List<BetterPlayerSubtitlesSource>? betterPlayerSubtitlesSourceList =
        betterPlayerDataSource.subtitles;
    if (betterPlayerSubtitlesSourceList != null) {
      _betterPlayerSubtitlesSourceList
          .addAll(betterPlayerDataSource.subtitles!);
    }

    final isAdaptive =
        betterPlayerDataSource.type != BetterPlayerDataSourceType.podcast &&
            _isDataSourceAsms(betterPlayerDataSource);
    final waitForEmbeddedSubtitles = isAdaptive &&
        betterPlayerDataSource.useAsmsSubtitles == true &&
        betterPlayerDataSource.mediaCompanions == null;
    // An indexed MPD is already complete for Media3. Its Dart parser runs
    // synchronously before its first await. Let native buffering begin first
    // when only the quality menu (no audio or caption selection) needs it.
    final deferTrackMenu = isAdaptive &&
        _isAndroidNetworkVod(betterPlayerDataSource) &&
        betterPlayerDataSource.inlineDashManifest != null &&
        betterPlayerDataSource.useAsmsAudioTracks == false &&
        betterPlayerDataSource.useAsmsSubtitles == false;
    Future<void>? audioTrackDiscovery;
    if (isAdaptive && !deferTrackMenu) {
      final generation = _subtitleLoadGeneration;
      final discovery = _setupAsmsDataSource(betterPlayerDataSource,
              initialAudioTrackSelector: initialAudioTrackSelector)
          .then<void>((_) {
        if (waitForEmbeddedSubtitles &&
            !_disposed &&
            identical(_betterPlayerDataSource, betterPlayerDataSource)) {
          // Keep a track chosen while the manifest was loading.
          _setupSubtitles(selectDefault: generation == _subtitleLoadGeneration);
        }
      });
      if (initialAudioTrackSelector != null &&
          betterPlayerDataSource.useAsmsAudioTracks == true) {
        // Explicit audio restoration is the only reason to briefly hold
        // playback for discovery. Native setup continues concurrently.
        audioTrackDiscovery = discovery.catchError((Object _) {});
      } else {
        unawaited(discovery);
      }
    }
    if (!waitForEmbeddedSubtitles) {
      _setupSubtitles();
    }

    ///Process data source
    void loadTrackMenu() {
      if (!_disposed && sourceGeneration == _sourceGeneration) {
        unawaited(_setupAsmsDataSource(betterPlayerDataSource));
      }
    }

    if (adoptedPausedSource) {
      if (deferTrackMenu) loadTrackMenu();
      _onVideoPlayerChanged();
      if (videoPlayerController?.value.hasError == true) return;
      await _initializeVideo();
      if (videoPlayerController?.value.hasError == true) return;
    } else {
      await _setupDataSource(betterPlayerDataSource,
          onSourceDispatched: deferTrackMenu ? loadTrackMenu : null,
          initialPosition: initialPosition,
          initialDashHeight: dashHeight,
          fastDashStartupFallback: fastDashStartupFallback,
          canStartPlayback: canStartPlayback);
    }
    if (audioTrackDiscovery != null) {
      // A missing or slow track menu cannot prevent video playback. If its
      // admitted discovery completes later it still applies the same choice.
      await audioTrackDiscovery.timeout(const Duration(seconds: 2),
          onTimeout: () {});
    }
    // Android already selected the starting track. A default sent here would
    // discard the cap and any track chosen while the source was preparing.
    if (dashHeight == null &&
        !_disposed &&
        sourceGeneration == _sourceGeneration) {
      setTrack(BetterPlayerAsmsTrack.defaultTrack());
    }
  }

  ///Configure subtitles based on subtitles source.
  void _setupSubtitles({bool selectDefault = true}) {
    _betterPlayerSubtitlesSourceList.add(
      BetterPlayerSubtitlesSource(type: BetterPlayerSubtitlesSourceType.none),
    );
    if (!selectDefault) return;
    final defaultSubtitle = _betterPlayerSubtitlesSourceList
        .firstWhereOrNull((element) => element.selectedByDefault == true);

    ///Setup subtitles (none is default)
    setupSubtitleSource(
        defaultSubtitle ?? _betterPlayerSubtitlesSourceList.last,
        sourceInitialize: true);
  }

  ///Check if given [betterPlayerDataSource] is HLS / DASH-type data source.
  bool _isDataSourceAsms(BetterPlayerDataSource betterPlayerDataSource) =>
      (BetterPlayerAsmsUtils.isDataSourceHls(betterPlayerDataSource.url) ||
          betterPlayerDataSource.videoFormat == BetterPlayerVideoFormat.hls) ||
      (BetterPlayerAsmsUtils.isDataSourceDash(betterPlayerDataSource.url) ||
          betterPlayerDataSource.videoFormat == BetterPlayerVideoFormat.dash);

  ///Configure HLS / DASH data source based on provided data source and configuration.
  ///This method configures tracks, subtitles and audio tracks from given
  ///master playlist.
  Future _setupAsmsDataSource(BetterPlayerDataSource source,
      {BetterPlayerAsmsAudioTrack? Function(List<BetterPlayerAsmsAudioTrack>)?
          initialAudioTrackSelector}) async {
    final sourceGeneration = _sourceGeneration;
    final manifest = source.inlineDashManifest;
    final companionPolicy = source.mediaCompanions;
    // Native Media3 owns companion routing. Dart discovery may inspect the
    // selected frontend's manifest, but cannot contact companion addresses.
    if (companionPolicy != null) {
      final uri = Uri.tryParse(source.url);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.origin != companionPolicy['origin']) return;
    }
    final data = manifest ??
        (companionPolicy == null
            ? await BetterPlayerAsmsUtils.getDataFromUrl(
                source.url, _getHeaders())
            : await source.trackManifestLoader?.call(source.url));
    if (data != null) {
      final response = manifest != null
          ? await BetterPlayerDashUtils.parse(data, source.url)
          : await BetterPlayerAsmsUtils.parse(data, source.url,
              loadSubtitles:
                  source.useAsmsSubtitles == true && companionPolicy == null);
      if (_disposed ||
          sourceGeneration != _sourceGeneration ||
          !identical(_betterPlayerDataSource, source)) return;

      /// Load tracks
      if (_betterPlayerDataSource?.useAsmsTracks == true) {
        _betterPlayerAsmsTracks = response.tracks ?? [];
      }

      /// Load subtitles
      if (source.useAsmsSubtitles == true && companionPolicy == null) {
        final List<BetterPlayerAsmsSubtitle> asmsSubtitles =
            response.subtitles ?? [];
        asmsSubtitles.forEach((BetterPlayerAsmsSubtitle asmsSubtitle) {
          _betterPlayerSubtitlesSourceList.add(
            BetterPlayerSubtitlesSource(
              type: BetterPlayerSubtitlesSourceType.network,
              name: asmsSubtitle.name,
              urls: asmsSubtitle.realUrls,
              asmsIsSegmented: asmsSubtitle.isSegmented,
              asmsSegmentsTime: asmsSubtitle.segmentsTime,
              asmsSegments: asmsSubtitle.segments,
              selectedByDefault: asmsSubtitle.isDefault,
            ),
          );
        });
      }

      ///Load audio tracks
      if (betterPlayerDataSource?.useAsmsAudioTracks == true &&
          _isDataSourceAsms(betterPlayerDataSource!)) {
        _betterPlayerAsmsAudioTracks = response.audios ?? [];
        if (_betterPlayerAsmsAudioTracks?.isNotEmpty == true &&
            _betterPlayerAsmsAudioTrack == null &&
            _pendingAudioTrack == null) {
          final tracks = _betterPlayerAsmsAudioTracks!;
          final preferred = initialAudioTrackSelector?.call(tracks);
          final fallback = _defaultAudioTrack(tracks);
          if (preferred != null || fallback != null) {
            unawaited(setAudioTrack((preferred ?? fallback)!));
          } else if (_hasCurrentDataSourceInitialized) {
            unawaited(_readSelectedAudioTrack());
          }
        }
      }
    }
  }

  ///Setup subtitles to be displayed from given subtitle source.
  ///If subtitles source is segmented then don't load videos at start. Videos
  ///will load with just in time policy.
  Future<void> setupSubtitleSource(BetterPlayerSubtitlesSource subtitlesSource,
      {bool sourceInitialize = false}) async {
    if (_disposed) return;
    final generation = ++_subtitleLoadGeneration;
    _asmsSegmentsLoading = false;
    final subtitlesParsed = <BetterPlayerSubtitle>[];
    try {
      if (subtitlesSource.type != BetterPlayerSubtitlesSourceType.none &&
          subtitlesSource.asmsIsSegmented != true) {
        subtitlesParsed.addAll(
            await BetterPlayerSubtitlesFactory.parseSubtitles(subtitlesSource));
        if (subtitlesParsed.isEmpty) {
          throw const FormatException('The subtitle track contains no cues.');
        }
      }
    } catch (error) {
      if (!_disposed && generation == _subtitleLoadGeneration) {
        _postEvent(BetterPlayerEvent(BetterPlayerEventType.subtitleLoadFailed,
            parameters: {'source': subtitlesSource, 'exception': error}));
      }
      return;
    }
    if (_disposed || generation != _subtitleLoadGeneration) return;

    _betterPlayerSubtitlesSource = subtitlesSource;
    subtitlesLines
      ..clear()
      ..addAll(subtitlesParsed);
    _asmsSegmentsLoaded.clear();
    _asmsSegmentsLoading = false;

    _hasActiveSubtitleTrack.value =
        subtitlesSource.type != BetterPlayerSubtitlesSourceType.none;
    _postEvent(BetterPlayerEvent(BetterPlayerEventType.changedSubtitles));
    if (!sourceInitialize) {
      _postControllerEvent(BetterPlayerControllerEvent.changeSubtitles);
    }
  }

  ///Load ASMS subtitles segments for given [position].
  ///Segments are being loaded within range (current video position;endPosition)
  ///where endPosition is based on time segment detected in HLS playlist. If
  ///time segment is not present then 5000 ms will be used. Also time segment
  ///is multiplied by 5 to increase window of duration.
  ///Segments are also cached, so same segment won't load twice. Only one
  ///pack of segments can be load at given time.
  Future _loadAsmsSubtitlesSegments(Duration position) async {
    if (_asmsSegmentsLoading) return;
    final generation = _subtitleLoadGeneration;
    try {
      _asmsSegmentsLoading = true;
      final BetterPlayerSubtitlesSource? source = _betterPlayerSubtitlesSource;
      final Duration loadDurationEnd = Duration(
          milliseconds: position.inMilliseconds +
              5 * (_betterPlayerSubtitlesSource?.asmsSegmentsTime ?? 5000));

      final segmentsToLoad = _betterPlayerSubtitlesSource?.asmsSegments
          ?.where((segment) {
            return segment.startTime > position &&
                segment.endTime < loadDurationEnd &&
                !_asmsSegmentsLoaded.contains(segment.realUrl);
          })
          .map((segment) => segment.realUrl)
          .toList();

      if (segmentsToLoad != null && segmentsToLoad.isNotEmpty) {
        final subtitlesParsed =
            await BetterPlayerSubtitlesFactory.parseSubtitles(
                BetterPlayerSubtitlesSource(
          type: _betterPlayerSubtitlesSource!.type,
          headers: _betterPlayerSubtitlesSource!.headers,
          urls: segmentsToLoad,
        ));

        ///Additional check if current source of subtitles is same as source
        ///used to start loading subtitles. It can be different when user
        ///changes subtitles and there was already pending load.
        if (!_disposed &&
            generation == _subtitleLoadGeneration &&
            source == _betterPlayerSubtitlesSource) {
          subtitlesLines.addAll(subtitlesParsed);
          _asmsSegmentsLoaded.addAll(segmentsToLoad);
        }
      }
    } catch (exception) {
      BetterPlayerUtils.log("Load ASMS subtitle segments failed: $exception");
    } finally {
      if (generation == _subtitleLoadGeneration) {
        _asmsSegmentsLoading = false;
      }
    }
  }

  ///Get VideoFormat from BetterPlayerVideoFormat (adapter method which translates
  ///to video_player supported format).
  VideoFormat? _getVideoFormat(
      BetterPlayerVideoFormat? betterPlayerVideoFormat) {
    if (betterPlayerVideoFormat == null) {
      return null;
    }
    switch (betterPlayerVideoFormat) {
      case BetterPlayerVideoFormat.dash:
        return VideoFormat.dash;
      case BetterPlayerVideoFormat.hls:
        return VideoFormat.hls;
      case BetterPlayerVideoFormat.ss:
        return VideoFormat.ss;
      case BetterPlayerVideoFormat.other:
        return VideoFormat.other;
    }
  }

  bool _isAndroidNetworkVod(BetterPlayerDataSource source) =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      source.type == BetterPlayerDataSourceType.network &&
      source.liveStream != true;

  Future<void> _setNetworkSource(
    VideoPlayerController controller,
    BetterPlayerDataSource source, {
    VoidCallback? onSourceDispatched,
    bool Function()? canStartPlayback,
    Duration? initialPosition,
    int? initialDashHeight,
    bool retryDashTrack = false,
    bool fastDashStartupFallback = false,
    String? pausedPlaybackToken,
    bool adoptPaused = false,
  }) {
    final notification = source.notificationConfiguration;
    final cache = source.cacheConfiguration;
    final drm = source.drmConfiguration;
    return controller.setNetworkDataSource(
      source.url,
      onSourceDispatched: onSourceDispatched,
      canStartPlayback: canStartPlayback,
      headers: _getHeaders(source),
      useCache: cache?.useCache ?? false,
      maxCacheSize: cache?.maxCacheSize ?? 0,
      maxCacheFileSize: cache?.maxCacheFileSize ?? 0,
      cacheKey: cache?.key,
      playbackCache: source.playbackCache,
      mediaCompanions: source.mediaCompanions,
      showNotification: notification?.showNotification,
      title: notification?.title,
      author: notification?.author,
      imageUrl: notification?.imageUrl,
      notificationChannelName: notification?.notificationChannelName,
      overriddenDuration: source.overriddenDuration,
      formatHint: _getVideoFormat(source.videoFormat),
      inlineDashManifest: source.inlineDashManifest,
      liveStream: source.liveStream == true,
      initialPosition: initialPosition,
      initialDashHeight: initialDashHeight,
      retryDashTrack: retryDashTrack,
      fastDashStartupFallback: fastDashStartupFallback,
      pausedPlaybackToken: pausedPlaybackToken,
      adoptPaused: adoptPaused,
      licenseUrl: drm?.licenseUrl,
      certificateUrl: drm?.certificateUrl,
      drmHeaders: drm?.headers,
      activityName: notification?.activityName,
      clearKey: drm?.clearKey,
      videoExtension: source.videoExtension,
    );
  }

  ///Internal method which invokes videoPlayerController source setup.
  Future<void> _setupDataSource(BetterPlayerDataSource betterPlayerDataSource,
      {VoidCallback? onSourceDispatched,
      Duration? initialPosition,
      int? initialDashHeight,
      bool retryDashTrack = false,
      bool fastDashStartupFallback = false,
      bool Function()? canStartPlayback}) async {
    final sourceGeneration = _sourceGeneration;
    final androidNetworkVod = _isAndroidNetworkVod(betterPlayerDataSource);
    final nativeInitialPosition = androidNetworkVod ? initialPosition : null;
    switch (betterPlayerDataSource.type) {
      case BetterPlayerDataSourceType.podcast:
        await videoPlayerController
            ?.setPodcastDataSource(betterPlayerDataSource.url);
        break;
      case BetterPlayerDataSourceType.network:
        final controller = videoPlayerController;
        if (controller != null) {
          await _setNetworkSource(controller, betterPlayerDataSource,
              onSourceDispatched: onSourceDispatched,
              canStartPlayback: canStartPlayback,
              initialPosition: nativeInitialPosition,
              initialDashHeight: androidNetworkVod ? initialDashHeight : null,
              retryDashTrack: retryDashTrack,
              fastDashStartupFallback:
                  androidNetworkVod && fastDashStartupFallback);
        }
        break;
      case BetterPlayerDataSourceType.file:
        final file = File(betterPlayerDataSource.url);
        if (!file.existsSync()) {
          BetterPlayerUtils.log(
              "File ${file.path} doesn't exists. This may be because "
              "you're acessing file from native path and Flutter doesn't "
              "recognize this path.");
        }

        await videoPlayerController?.setFileDataSource(
            File(betterPlayerDataSource.url),
            showNotification: _betterPlayerDataSource
                ?.notificationConfiguration?.showNotification,
            title: _betterPlayerDataSource?.notificationConfiguration?.title,
            author: _betterPlayerDataSource?.notificationConfiguration?.author,
            imageUrl:
                _betterPlayerDataSource?.notificationConfiguration?.imageUrl,
            notificationChannelName: _betterPlayerDataSource
                ?.notificationConfiguration?.notificationChannelName,
            overriddenDuration: _betterPlayerDataSource!.overriddenDuration,
            activityName: _betterPlayerDataSource
                ?.notificationConfiguration?.activityName,
            clearKey: _betterPlayerDataSource?.drmConfiguration?.clearKey);
        break;
      case BetterPlayerDataSourceType.memory:
        final file = await _createFile(_betterPlayerDataSource!.bytes!,
            extension: _betterPlayerDataSource!.videoExtension);

        if (file.existsSync()) {
          await videoPlayerController?.setFileDataSource(file,
              showNotification: _betterPlayerDataSource
                  ?.notificationConfiguration?.showNotification,
              title: _betterPlayerDataSource?.notificationConfiguration?.title,
              author:
                  _betterPlayerDataSource?.notificationConfiguration?.author,
              imageUrl:
                  _betterPlayerDataSource?.notificationConfiguration?.imageUrl,
              notificationChannelName: _betterPlayerDataSource
                  ?.notificationConfiguration?.notificationChannelName,
              overriddenDuration: _betterPlayerDataSource!.overriddenDuration,
              activityName: _betterPlayerDataSource
                  ?.notificationConfiguration?.activityName,
              clearKey: _betterPlayerDataSource?.drmConfiguration?.clearKey);
          _tempFiles.add(file);
        } else {
          throw ArgumentError("Couldn't create file from memory.");
        }
        break;
    }
    if (_disposed || sourceGeneration != _sourceGeneration) return;
    await _initializeVideo(
        startAt: nativeInitialPosition == null
            ? initialPosition ?? betterPlayerConfiguration.startAt
            : null);
  }

  ///Create file from provided list of bytes. File will be created in temporary
  ///directory.
  Future<File> _createFile(List<int> bytes,
      {String? extension = "temp"}) async {
    final String dir = (await getTemporaryDirectory()).path;
    final File temp = File(
        '$dir/better_player_${DateTime.now().millisecondsSinceEpoch}.$extension');
    await temp.writeAsBytes(bytes);
    return temp;
  }

  ///Initializes video based on configuration. Invoke actions which need to be
  ///run on player start.
  Future<void> _initializeVideo({Duration? startAt}) async {
    final sourceGeneration = _sourceGeneration;
    final native = videoPlayerController;
    if (native == null ||
        !native.isFirstSource ||
        !_isAndroidNetworkVod(_betterPlayerDataSource!) ||
        native.value.isLooping != betterPlayerConfiguration.looping) {
      setLooping(betterPlayerConfiguration.looping);
    }
    _videoEventStreamSubscription?.cancel();
    _videoEventStreamSubscription = null;

    _videoEventStreamSubscription = videoPlayerController
        ?.videoEventStreamController.stream
        .listen(_handleVideoEvent);

    final fullScreenByDefault = betterPlayerConfiguration.fullScreenByDefault;
    if (betterPlayerConfiguration.autoPlay) {
      if (fullScreenByDefault && !isFullScreen) {
        enterFullScreen();
      }
      if (_isAutomaticPlayPauseHandled()) {
        if (_appLifecycleState == AppLifecycleState.resumed &&
            _isPlayerVisible) {
          await play();
        } else {
          _wasPlayingBeforePause = true;
        }
      } else {
        await play();
      }
    } else {
      if (fullScreenByDefault) {
        enterFullScreen();
      }
    }

    if (startAt != null &&
        !_disposed &&
        sourceGeneration == _sourceGeneration) {
      // Finish the resume seek before the caller can play. Its captured paused
      // state must not arrive later and override that explicit play command.
      await seekTo(startAt);
    }
  }

  ///Method which is invoked when full screen changes.
  Future<void> _onFullScreenStateChanged() async {
    if (videoPlayerController?.value.isPlaying == true && !_isFullScreen) {
      enterFullScreen();
      videoPlayerController?.removeListener(_onFullScreenStateChanged);
    }
  }

  ///Enables full screen mode in player. This will trigger route change.
  void enterFullScreen() {
    _isFullScreen = true;
    _postControllerEvent(BetterPlayerControllerEvent.openFullscreen);
  }

  ///Disables full screen mode in player. This will trigger route change.
  void exitFullScreen() {
    _isFullScreen = false;
    _postControllerEvent(BetterPlayerControllerEvent.hideFullscreen);
  }

  ///Enables/disables full screen mode based on current fullscreen state.
  void toggleFullScreen() {
    _isFullScreen = !_isFullScreen;
    if (_isFullScreen) {
      _postControllerEvent(BetterPlayerControllerEvent.openFullscreen);
    } else {
      _postControllerEvent(BetterPlayerControllerEvent.hideFullscreen);
    }
  }

  ///Start video playback. Play will be triggered only if current lifecycle state
  ///is resumed.
  Future<void> play() async {
    if (videoPlayerController == null) {
      throw StateError("The data source has not been initialized");
    }

    if (_appLifecycleState == AppLifecycleState.resumed) {
      await videoPlayerController!.play();
      _hasCurrentDataSourceStarted = true;
      _wasPlayingBeforePause = null;
      _postEvent(BetterPlayerEvent(BetterPlayerEventType.play));
      _postControllerEvent(BetterPlayerControllerEvent.play);
    }
  }

  ///Enables/disables looping (infinity playback) mode.
  Future<void> setLooping(bool looping) async {
    if (videoPlayerController == null) {
      throw StateError("The data source has not been initialized");
    }

    await videoPlayerController!.setLooping(looping);
  }

  ///Stop video playback.
  Future<void> pause() async {
    if (videoPlayerController == null) {
      throw StateError("The data source has not been initialized");
    }

    await videoPlayerController!.pause();
    _postEvent(BetterPlayerEvent(BetterPlayerEventType.pause));
  }

  ///Move player to specific position/moment of the video.
  Future<void> seekTo(Duration moment) async {
    final controller = videoPlayerController;
    if (controller == null) {
      throw StateError("The data source has not been initialized");
    }
    final duration = controller.value.duration;
    if (duration == null) {
      throw StateError("The video has not been initialized yet.");
    }
    if (duration <= Duration.zero) return;

    final sourceGeneration = _sourceGeneration;
    final seekRevision = ++_seekRevision;
    await controller.seekTo(moment);
    if (_disposed ||
        sourceGeneration != _sourceGeneration ||
        seekRevision != _seekRevision ||
        !identical(controller, videoPlayerController)) {
      return;
    }

    _postEvent(BetterPlayerEvent(BetterPlayerEventType.seekTo,
        parameters: <String, dynamic>{_durationParameter: moment}));

    final Duration? currentDuration = videoPlayerController!.value.duration;
    if (currentDuration == null) {
      return;
    }
    if (moment > currentDuration) {
      _postEvent(BetterPlayerEvent(BetterPlayerEventType.finished));
    } else {
      cancelNextVideoTimer();
    }
  }

  ///Set volume of player. Allows values from 0.0 to 1.0.
  Future<void> setVolume(double volume) async {
    if (volume < 0.0 || volume > 1.0) {
      BetterPlayerUtils.log("Volume must be between 0.0 and 1.0");
      throw ArgumentError("Volume must be between 0.0 and 1.0");
    }
    if (videoPlayerController == null) {
      BetterPlayerUtils.log("The data source has not been initialized");
      throw StateError("The data source has not been initialized");
    }
    await videoPlayerController!.setVolume(volume);
    _postEvent(BetterPlayerEvent(
      BetterPlayerEventType.setVolume,
      parameters: <String, dynamic>{_volumeParameter: volume},
    ));
  }

  /// Changes the playback speed, then reports the accepted value.
  Future<void> setSpeed(double speed) async {
    final controller = videoPlayerController;
    if (controller == null) {
      throw StateError("The data source has not been initialized");
    }
    final generation = _sourceGeneration;
    await controller.setSpeed(speed);
    if (_disposed || generation != _sourceGeneration) return;
    _postEvent(
      BetterPlayerEvent(
        BetterPlayerEventType.setSpeed,
        parameters: <String, dynamic>{
          _speedParameter: speed,
        },
      ),
    );
  }

  Future<bool> startReversePlayback(double rate,
          {required bool playAudio}) async =>
      await videoPlayerController?.startReversePlayback(rate,
          playAudio: playAudio) ??
      false;

  Future<Duration?> stopReversePlayback(
          {required bool resume, bool commitTarget = true}) async =>
      videoPlayerController?.stopReversePlayback(
          resume: resume, commitTarget: commitTarget);

  /// Sets audio pitch independently of speed. A factor of 1.0 is unchanged.
  /// Independent pitch is supported by the Android player.
  Future<void> setPitch(double pitch) async {
    if (!pitch.isFinite || pitch <= 0) {
      throw ArgumentError.value(pitch, 'pitch', 'Must be positive and finite');
    }
    final controller = videoPlayerController;
    if (controller == null) {
      throw StateError('The data source has not been initialized');
    }
    await controller.setPitch(pitch);
    _postEvent(BetterPlayerEvent(
      BetterPlayerEventType.setPitch,
      parameters: <String, dynamic>{'pitch': pitch},
    ));
  }

  ///Flag which determines whenever player is playing or not.
  bool? isPlaying() {
    if (videoPlayerController == null) {
      throw StateError("The data source has not been initialized");
    }
    return videoPlayerController!.value.isPlaying;
  }

  ///Flag which determines whenever player is loading video data or not.
  bool? isBuffering() {
    if (videoPlayerController == null) {
      throw StateError("The data source has not been initialized");
    }
    return videoPlayerController!.value.isBuffering;
  }

  ///Show or hide controls manually
  void setControlsVisibility(bool isVisible) {
    _controlsVisibilityStreamController.add(isVisible);
  }

  ///Enable/disable controls (when enabled = false, controls will be always hidden)
  void setControlsEnabled(bool enabled) {
    if (!enabled) {
      _controlsVisibilityStreamController.add(false);
    }
    _controlsEnabled = enabled;
  }

  ///Internal method, used to trigger CONTROLS_VISIBLE or CONTROLS_HIDDEN event
  ///once controls state changed.
  void toggleControlsVisibility(bool isVisible) {
    _postEvent(isVisible
        ? BetterPlayerEvent(BetterPlayerEventType.controlsVisible)
        : BetterPlayerEvent(BetterPlayerEventType.controlsHiddenEnd));
  }

  ///Send player event. Shouldn't be used manually.
  void postEvent(BetterPlayerEvent betterPlayerEvent) {
    _postEvent(betterPlayerEvent);
  }

  ///Send player event to all listeners.
  void _postEvent(BetterPlayerEvent betterPlayerEvent) {
    for (final Function(BetterPlayerEvent)? eventListener in _eventListeners) {
      if (eventListener != null) {
        eventListener(betterPlayerEvent);
      }
    }
  }

  /// Current startup outcome for a selected source that was prepared before
  /// its foreground listener was attached.
  BetterPlayerEvent? get currentSourceInitializationEvent {
    final value = videoPlayerController?.value;
    if (value == null) return null;
    if (value.hasError) return _videoErrorEvent(value);
    if (value.initialized) return _videoInitializedEvent(value);
    return null;
  }

  BetterPlayerEvent _videoErrorEvent(VideoPlayerValue value) =>
      BetterPlayerEvent(
        BetterPlayerEventType.exception,
        parameters: <String, dynamic>{
          "exception": value.errorDescription,
          "backendRetryable": value.backendRetryable,
          "networkTransportFailure": value.networkTransportFailure,
          "instanceRetryable": value.instanceRetryable,
          "instanceRetryDisallowed": value.instanceRetryDisallowed,
          "nerdVpnRateLimited": value.nerdVpnRateLimited,
          "mediaOriginBlocked": value.mediaOriginBlocked,
          "nadekoMediaRefused": value.nadekoMediaRefused,
        },
      );

  BetterPlayerEvent _videoInitializedEvent(VideoPlayerValue value) =>
      BetterPlayerEvent(BetterPlayerEventType.initialized, parameters: {
        "duration": value.duration,
        "size": value.size,
        "key": _betterPlayerGlobalKey,
        "isLiveStream": value.isLiveStream,
      });

  ///Listener used to handle video player changes.
  void _onVideoPlayerChanged() async {
    final VideoPlayerValue currentVideoPlayerValue =
        videoPlayerController?.value ??
            VideoPlayerValue(duration: const Duration());

    if (currentVideoPlayerValue.hasError) {
      _videoPlayerValueOnError ??= currentVideoPlayerValue;
      _postEvent(_videoErrorEvent(currentVideoPlayerValue));
    } else if (currentVideoPlayerValue.initialized &&
        !_hasCurrentDataSourceInitialized) {
      _hasCurrentDataSourceInitialized = true;
      if (_audioSelection != null) {
        _applyAudioTrack();
      } else {
        unawaited(_readSelectedAudioTrack());
      }
      debugPrint(
          "BetterPlayerController: Video initialized ${currentVideoPlayerValue.isLiveStream}");
      _postEvent(_videoInitializedEvent(currentVideoPlayerValue));
    }
    if (currentVideoPlayerValue.isPip) {
      _wasInPipMode = true;
    } else if (_wasInPipMode) {
      _postEvent(BetterPlayerEvent(BetterPlayerEventType.pipStop));
      _wasInPipMode = false;
      if (!_wasInFullScreenBeforePiP) {
        exitFullScreen();
      }
      if (_wasControlsEnabledBeforePiP) {
        setControlsEnabled(true);
      }
      videoPlayerController?.refresh();
    }

    if (_betterPlayerSubtitlesSource?.asmsIsSegmented == true) {
      _loadAsmsSubtitlesSegments(currentVideoPlayerValue.position);
    }

    final int now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastPositionSelection > 500) {
      _lastPositionSelection = now;
      _postEvent(
        BetterPlayerEvent(
          BetterPlayerEventType.progress,
          parameters: <String, dynamic>{
            _progressParameter: currentVideoPlayerValue.position,
            _durationParameter: currentVideoPlayerValue.duration
          },
        ),
      );
    }
  }

  ///Add event listener which listens to player events.
  void addEventsListener(Function(BetterPlayerEvent) eventListener) {
    _eventListeners.add(eventListener);
  }

  ///Remove event listener. This method should be called once you're disposing
  ///Better Player.
  void removeEventsListener(Function(BetterPlayerEvent) eventListener) {
    _eventListeners.remove(eventListener);
  }

  ///Flag which determines whenever player is playing live data source.
  bool isLiveStream() {
    if (_betterPlayerDataSource == null) {
      BetterPlayerUtils.log("The data source has not been initialized");
      throw StateError("The data source has not been initialized");
    }
    return _betterPlayerDataSource!.liveStream == true;
  }

  ///Flag which determines whenever player data source has been initialized.
  bool? isVideoInitialized() {
    if (videoPlayerController == null) {
      BetterPlayerUtils.log("The data source has not been initialized");
      throw StateError("The data source has not been initialized");
    }
    return videoPlayerController?.value.initialized;
  }

  ///Start timer which will trigger next video. Used in playlist. Do not use
  ///manually.
  void startNextVideoTimer() {
    if (_nextVideoTimer == null) {
      if (betterPlayerPlaylistConfiguration == null) {
        BetterPlayerUtils.log(
            "BettterPlayerPlaylistConifugration has not been set!");
        throw StateError(
            "BettterPlayerPlaylistConifugration has not been set!");
      }

      _nextVideoTime =
          betterPlayerPlaylistConfiguration!.nextVideoDelay.inSeconds;
      _nextVideoTimeStreamController.add(_nextVideoTime);
      if (_nextVideoTime == 0) {
        return;
      }

      _nextVideoTimer =
          Timer.periodic(const Duration(milliseconds: 1000), (_timer) async {
        if (_nextVideoTime == 1) {
          _timer.cancel();
          _nextVideoTimer = null;
        }
        if (_nextVideoTime != null) {
          _nextVideoTime = _nextVideoTime! - 1;
        }
        _nextVideoTimeStreamController.add(_nextVideoTime);
      });
    }
  }

  ///Cancel next video timer. Used in playlist. Do not use manually.
  void cancelNextVideoTimer() {
    _nextVideoTime = null;
    _nextVideoTimeStreamController.add(_nextVideoTime);
    _nextVideoTimer?.cancel();
    _nextVideoTimer = null;
  }

  ///Play next video form playlist. Do not use manually.
  void playNextVideo() {
    _nextVideoTime = 0;
    _nextVideoTimeStreamController.add(_nextVideoTime);
    _postEvent(BetterPlayerEvent(BetterPlayerEventType.changedPlaylistItem));
    cancelNextVideoTimer();
  }

  ///Setup track parameters for currently played video. Can be only used for HLS or DASH
  ///data source.
  void setTrack(BetterPlayerAsmsTrack track) {
    if (videoPlayerController == null) {
      throw StateError("The data source has not been initialized");
    }
    _postEvent(BetterPlayerEvent(BetterPlayerEventType.changedTrack,
        parameters: <String, dynamic>{
          "id": track.id,
          "width": track.width,
          "height": track.height,
          "bitrate": track.bitrate,
          "frameRate": track.frameRate,
          "codecs": track.codecs,
          "mimeType": track.mimeType,
        }));

    videoPlayerController!
        .setTrackParameters(track.width, track.height, track.bitrate);
    _betterPlayerAsmsTrack = track;
  }

  ///Check if player can be played/paused automatically
  bool _isAutomaticPlayPauseHandled() {
    return !(_betterPlayerDataSource
                ?.notificationConfiguration?.showNotification ==
            true) &&
        betterPlayerConfiguration.handleLifecycle;
  }

  ///Listener which handles state of player visibility. If player visibility is
  ///below 0.0 then video will be paused. When value is greater than 0, video
  ///will play again. If there's different handler of visibility then it will be
  ///used. If showNotification is set in data source or handleLifecycle is false
  /// then this logic will be ignored.
  void onPlayerVisibilityChanged(double visibilityFraction) async {
    _isPlayerVisible = visibilityFraction > 0;
    if (_disposed) {
      return;
    }
    _postEvent(
        BetterPlayerEvent(BetterPlayerEventType.changedPlayerVisibility));

    if (_isAutomaticPlayPauseHandled()) {
      if (betterPlayerConfiguration.playerVisibilityChangedBehavior != null) {
        betterPlayerConfiguration
            .playerVisibilityChangedBehavior!(visibilityFraction);
      } else {
        if (visibilityFraction == 0) {
          _wasPlayingBeforePause ??= isPlaying();
          pause();
        } else {
          if (_wasPlayingBeforePause == true && !isPlaying()!) {
            play();
          }
        }
      }
    }
  }

  ///Set different resolution (quality) for video
  void setResolution(String url) async {
    if (videoPlayerController == null) {
      throw StateError("The data source has not been initialized");
    }
    final position = await videoPlayerController!.position;
    final wasPlayingBeforeChange = isPlaying()!;
    pause();
    await setupDataSource(betterPlayerDataSource!.copyWith(url: url));
    await seekTo(position!);
    if (wasPlayingBeforeChange) {
      play();
    }
    _postEvent(BetterPlayerEvent(
      BetterPlayerEventType.changedResolution,
      parameters: <String, dynamic>{"url": url},
    ));
  }

  ///Setup translations for given locale. In normal use cases it shouldn't be
  ///called manually.
  void setupTranslations(Locale locale) {
    // ignore: unnecessary_null_comparison
    if (locale != null) {
      final String languageCode = locale.languageCode;
      translations = betterPlayerConfiguration.translations?.firstWhereOrNull(
              (translations) => translations.languageCode == languageCode) ??
          _getDefaultTranslations(locale);
    } else {
      BetterPlayerUtils.log("Locale is null. Couldn't setup translations.");
    }
  }

  ///Setup default translations for selected user locale. These translations
  ///are pre-build in.
  BetterPlayerTranslations _getDefaultTranslations(Locale locale) {
    final String languageCode = locale.languageCode;
    switch (languageCode) {
      case "pl":
        return BetterPlayerTranslations.polish();
      case "zh":
        return BetterPlayerTranslations.chinese();
      case "hi":
        return BetterPlayerTranslations.hindi();
      case "tr":
        return BetterPlayerTranslations.turkish();
      case "vi":
        return BetterPlayerTranslations.vietnamese();
      case "es":
        return BetterPlayerTranslations.spanish();
      default:
        return BetterPlayerTranslations();
    }
  }

  ///Flag which determines whenever current data source has started.
  bool get hasCurrentDataSourceStarted => _hasCurrentDataSourceStarted;

  ///Set current lifecycle state. If state is [AppLifecycleState.resumed] then
  ///player starts playing again. if lifecycle is in [AppLifecycleState.paused]
  ///state, then video playback will stop. If showNotification is set in data
  ///source or handleLifecycle is false then this logic will be ignored.
  void setAppLifecycleState(AppLifecycleState appLifecycleState) {
    if (_isAutomaticPlayPauseHandled()) {
      _appLifecycleState = appLifecycleState;
      if (appLifecycleState == AppLifecycleState.resumed) {
        if (_wasPlayingBeforePause == true && _isPlayerVisible) {
          play();
        }
      }
      if (appLifecycleState == AppLifecycleState.paused) {
        _wasPlayingBeforePause ??= isPlaying();
        pause();
      }
    }
  }

  // ignore: use_setters_to_change_properties
  ///Setup overridden aspect ratio.
  void setOverriddenAspectRatio(double aspectRatio) {
    _overriddenAspectRatio = aspectRatio;
  }

  ///Get aspect ratio used in current video. If aspect ratio is null, then
  ///aspect ratio from BetterPlayerConfiguration will be used. Otherwise
  ///[_overriddenAspectRatio] will be used.
  double? getAspectRatio() {
    return _overriddenAspectRatio ?? betterPlayerConfiguration.aspectRatio;
  }

  // ignore: use_setters_to_change_properties
  ///Setup overridden fit.
  void setOverriddenFit(BoxFit fit) {
    _overriddenFit = fit;
  }

  ///Get fit used in current video. If fit is null, then fit from
  ///BetterPlayerConfiguration will be used. Otherwise [_overriddenFit] will be
  ///used.
  BoxFit getFit() {
    return _overriddenFit ?? betterPlayerConfiguration.fit;
  }

  ///Enable Picture in Picture (PiP) mode. [betterPlayerGlobalKey] is required
  ///to open PiP mode in iOS. When device is not supported, PiP mode won't be
  ///open.
  Future<void>? enablePictureInPicture(GlobalKey betterPlayerGlobalKey) async {
    if (videoPlayerController == null) {
      throw StateError("The data source has not been initialized");
    }

    final bool isPipSupported =
        (await videoPlayerController!.isPictureInPictureSupported()) ?? false;

    if (isPipSupported) {
      _wasInFullScreenBeforePiP = _isFullScreen;
      _wasControlsEnabledBeforePiP = _controlsEnabled;
      setControlsEnabled(false);
      if (Platform.isAndroid) {
        _wasInFullScreenBeforePiP = _isFullScreen;
        await videoPlayerController?.enablePictureInPicture(
            left: 0, top: 0, width: 0, height: 0);
        enterFullScreen();
        _postEvent(BetterPlayerEvent(BetterPlayerEventType.pipStart));
        return;
      }
      if (Platform.isIOS) {
        final RenderBox? renderBox = betterPlayerGlobalKey.currentContext!
            .findRenderObject() as RenderBox?;
        if (renderBox == null) {
          BetterPlayerUtils.log(
              "Can't show PiP. RenderBox is null. Did you provide valid global"
              " key?");
          return;
        }
        final Offset position = renderBox.localToGlobal(Offset.zero);
        return videoPlayerController?.enablePictureInPicture(
          left: position.dx,
          top: position.dy,
          width: renderBox.size.width,
          height: renderBox.size.height,
        );
      } else {
        BetterPlayerUtils.log("Unsupported PiP in current platform.");
      }
    } else {
      BetterPlayerUtils.log(
          "Picture in picture is not supported in this device. If you're "
          "using Android, please check if you're using activity v2 "
          "embedding.");
    }
  }

  ///Disable Picture in Picture mode if it's enabled.
  Future<void>? disablePictureInPicture() {
    if (videoPlayerController == null) {
      throw StateError("The data source has not been initialized");
    }
    return videoPlayerController!.disablePictureInPicture();
  }

  // ignore: use_setters_to_change_properties
  ///Set GlobalKey of BetterPlayer. Used in PiP methods called from controls.
  void setBetterPlayerGlobalKey(GlobalKey betterPlayerGlobalKey) {
    _betterPlayerGlobalKey = betterPlayerGlobalKey;
  }

  ///Check if picture in picture mode is supported in this device.
  Future<bool> isPictureInPictureSupported() async {
    if (videoPlayerController == null) {
      throw StateError("The data source has not been initialized");
    }

    final bool isPipSupported =
        (await videoPlayerController!.isPictureInPictureSupported()) ?? false;

    return isPipSupported && !_isFullScreen;
  }

  ///Handle VideoEvent when remote controls notification / PiP is shown
  void _handleVideoEvent(VideoEvent event) async {
    switch (event.eventType) {
      case VideoEventType.play:
        _postEvent(BetterPlayerEvent(BetterPlayerEventType.play));
        break;
      case VideoEventType.pause:
      case VideoEventType.nativePause:
        if (event.eventType == VideoEventType.nativePause) {
          _wasPlayingBeforePause = false;
        }
        _postEvent(BetterPlayerEvent(BetterPlayerEventType.pause));
        break;
      case VideoEventType.seek:
        _postEvent(BetterPlayerEvent(BetterPlayerEventType.seekTo));
        break;
      case VideoEventType.completed:
        final VideoPlayerValue? videoValue = videoPlayerController?.value;
        _postEvent(
          BetterPlayerEvent(
            BetterPlayerEventType.finished,
            parameters: <String, dynamic>{
              _progressParameter: videoValue?.position,
              _durationParameter: videoValue?.duration
            },
          ),
        );
        break;
      case VideoEventType.bufferingStart:
        _postEvent(BetterPlayerEvent(BetterPlayerEventType.bufferingStart));
        break;
      case VideoEventType.bufferingUpdate:
        _postEvent(BetterPlayerEvent(BetterPlayerEventType.bufferingUpdate,
            parameters: <String, dynamic>{
              _bufferedParameter: event.buffered,
            }));
        break;
      case VideoEventType.bufferingEnd:
        _postEvent(BetterPlayerEvent(BetterPlayerEventType.bufferingEnd));
        break;
      default:

        ///TODO: Handle when needed
        break;
    }
  }

  ///Setup controls always visible mode
  void setControlsAlwaysVisible(bool controlsAlwaysVisible) {
    _controlsAlwaysVisible = controlsAlwaysVisible;
    _controlsVisibilityStreamController.add(controlsAlwaysVisible);
  }

  ///Retry data source if playback failed.
  Future retryDataSource() async {
    final sourceGeneration = _sourceGeneration;
    final dashHeight = _initialDashHeight;
    await _setupDataSource(_betterPlayerDataSource!,
        initialDashHeight: dashHeight == null
            ? null
            : _betterPlayerAsmsTrack?.height ?? dashHeight,
        retryDashTrack: dashHeight != null);
    if (_disposed || sourceGeneration != _sourceGeneration) return;
    if (_videoPlayerValueOnError != null) {
      final position = _videoPlayerValueOnError!.position;
      await seekTo(position);
      if (_disposed || sourceGeneration != _sourceGeneration) return;
      await play();
      if (sourceGeneration == _sourceGeneration)
        _videoPlayerValueOnError = null;
    }
  }

  BetterPlayerAsmsAudioTrack? _defaultAudioTrack(
      List<BetterPlayerAsmsAudioTrack> tracks) {
    if (tracks.length == 1 || !tracks.first.isDash) return tracks.first;
    final defaults = tracks.where((track) => track.isDefault).toList();
    if (defaults.length == 1) return defaults.single;
    final main = tracks.where((track) => track.isMain).toList();
    if (main.length == 1) return main.single;
    final original = tracks.where((track) => track.isOriginal).toList();
    if (original.length == 1) return original.single;
    return null;
  }

  ///Set [audioTrack] in player. Works only for HLS or DASH streams.
  ///The result is true only after the native selector confirms the choice.
  Future<bool> setAudioTrack(BetterPlayerAsmsAudioTrack audioTrack) {
    if (_disposed) return Future.value(false);
    if (videoPlayerController == null) {
      throw StateError("The data source has not been initialized");
    }
    if (audioTrack.id == null) return resetAudioTrack();

    _completeAudioSelection(false);
    final selection = _audioSelection = Completer<bool>();
    _pendingAudioTrack = audioTrack;
    _applyAudioTrack();
    return selection.future;
  }

  Future<bool> resetAudioTrack() {
    if (_disposed) return Future.value(false);
    _completeAudioSelection(false);
    final selection = _audioSelection = Completer<bool>();
    _pendingAudioTrack = null;
    _applyAudioTrack();
    return selection.future;
  }

  void _completeAudioSelection(bool success) {
    final selection = _audioSelection;
    _audioSelection = null;
    if (selection != null && !selection.isCompleted) {
      selection.complete(success);
    }
  }

  Future<void> _applyAudioTrack() async {
    final selection = _audioSelection;
    if (_disposed || !_hasCurrentDataSourceInitialized || selection == null) {
      return;
    }
    final track = _pendingAudioTrack;
    final generation = _sourceGeneration;
    bool success = false;
    try {
      success = await videoPlayerController?.setAudioTrack(
            track?.label,
            track?.id,
            adaptationSetId: track?.adaptationSetId,
            language: track?.language,
            isDash: track?.isDash ?? false,
          ) ??
          false;
    } catch (_) {
      // The native selector may be unavailable during source replacement.
    }
    if (_disposed ||
        generation != _sourceGeneration ||
        !identical(_audioSelection, selection)) {
      return;
    }
    if (success) {
      _betterPlayerAsmsAudioTrack = track;
      if (track == null) await _readSelectedAudioTrack();
    }
    if (_disposed ||
        generation != _sourceGeneration ||
        !identical(_audioSelection, selection)) {
      return;
    }
    _pendingAudioTrack = null;
    _completeAudioSelection(success);
  }

  Future<void> _readSelectedAudioTrack() async {
    final generation = _sourceGeneration;
    final selection = _audioSelection;
    try {
      final selected = await videoPlayerController?.getSelectedAudioTrack();
      if (_disposed ||
          generation != _sourceGeneration ||
          !identical(selection, _audioSelection) ||
          selected == null) {
        return;
      }
      final tracks = _betterPlayerAsmsAudioTracks;
      if (tracks == null) return;
      final byId = tracks
          .where((track) =>
              track.adaptationSetId != null &&
              track.adaptationSetId == selected['adaptationSetId'])
          .toList();
      final index = selected['index'];
      _betterPlayerAsmsAudioTrack = byId.length == 1
          ? byId.single
          : index is int && index >= 0 && index < tracks.length
              ? tracks[index]
              : null;
    } catch (_) {
      // Older or non-native backends may not provide a confirmed selection.
    }
  }

  ///Enable or disable audio mixing with other sound within device.
  void setMixWithOthers(bool mixWithOthers) {
    if (videoPlayerController == null) {
      throw StateError("The data source has not been initialized");
    }

    videoPlayerController!.setMixWithOthers(mixWithOthers);
  }

  ///Clear all cached data. Video player controller must be initialized to
  ///clear the cache.
  Future<void> clearCache() async {
    return VideoPlayerController.clearCache();
  }

  ///Build headers map that will be used to setup video player controller. Apply
  ///DRM headers if available.
  Map<String, String?> _getHeaders([BetterPlayerDataSource? source]) {
    source ??= betterPlayerDataSource!;
    final headers = <String, String?>{...?source.headers};
    final drm = source.drmConfiguration;
    if (drm?.drmType == BetterPlayerDrmType.token && drm?.token != null) {
      headers[_authorizationHeader] = drm!.token!;
    }
    return headers;
  }

  ///PreCache a video. On Android, the future succeeds when
  ///the requested size, specified in
  ///[BetterPlayerCacheConfiguration.preCacheSize], is downloaded or when the
  ///complete file is downloaded if the file is smaller than the requested size.
  ///On iOS, the whole file will be downloaded, since [maxCacheFileSize] is
  ///currently not supported on iOS. On iOS, the video format must be in this
  ///list: https://github.com/sendyhalim/Swime/blob/master/Sources/MimeType.swift
  Future<void> preCache(BetterPlayerDataSource betterPlayerDataSource) async {
    final cacheConfig = betterPlayerDataSource.cacheConfiguration ??
        const BetterPlayerCacheConfiguration(useCache: true);

    final dataSource = DataSource(
      sourceType: DataSourceType.network,
      uri: betterPlayerDataSource.url,
      useCache: true,
      headers: betterPlayerDataSource.headers,
      mediaCompanions: betterPlayerDataSource.mediaCompanions,
      maxCacheSize: cacheConfig.maxCacheSize,
      maxCacheFileSize: cacheConfig.maxCacheFileSize,
      cacheKey: cacheConfig.key,
      videoExtension: betterPlayerDataSource.videoExtension,
    );

    return VideoPlayerController.preCache(dataSource, cacheConfig.preCacheSize);
  }

  ///Stop pre cache for given [betterPlayerDataSource]. If there was no pre
  ///cache started for given [betterPlayerDataSource] then it will be ignored.
  Future<void> stopPreCache(
      BetterPlayerDataSource betterPlayerDataSource) async {
    return VideoPlayerController.stopPreCache(betterPlayerDataSource.url,
        betterPlayerDataSource.cacheConfiguration?.key);
  }

  /// Sets the new [betterPlayerControlsConfiguration] instance in the
  /// controller.
  void setBetterPlayerControlsConfiguration(
      BetterPlayerControlsConfiguration betterPlayerControlsConfiguration) {
    this._betterPlayerControlsConfiguration = betterPlayerControlsConfiguration;
  }

  /// Add controller internal event.
  void _postControllerEvent(BetterPlayerControllerEvent event) {
    if (!_controllerEventStreamController.isClosed) {
      _controllerEventStreamController.add(event);
    }
  }

  ///Dispose BetterPlayerController. When [forceDispose] parameter is true, then
  ///autoDispose parameter will be overridden and controller will be disposed
  ///(if it wasn't disposed before).
  void dispose({bool forceDispose = false}) {
    if (!betterPlayerConfiguration.autoDispose && !forceDispose) {
      return;
    }
    if (!_disposed) {
      unawaited(_preparation?.dispose());
      _preparation = null;
      _discardPausedSource();
      if (videoPlayerController != null) {
        pause();
        videoPlayerController!.removeListener(_onFullScreenStateChanged);
        videoPlayerController!.removeListener(_onVideoPlayerChanged);
        videoPlayerController!.dispose();
      }
      _eventListeners.clear();
      _nextVideoTimer?.cancel();
      _nextVideoTimeStreamController.close();
      _controlsVisibilityStreamController.close();
      _videoEventStreamSubscription?.cancel();
      _completeAudioSelection(false);
      _pendingAudioTrack = null;
      _disposed = true;
      _subtitleFontSize.dispose();
      _hasActiveSubtitleTrack.dispose();
      _subtitleControlInsets.dispose();
      _subtitleOffset.dispose();
      _controllerEventStreamController.close();

      ///Delete files async
      _tempFiles.forEach((file) => file.delete());
    }
  }
}
