import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:videre_proxy/videre_proxy.dart' show PlaybackCache;
import 'package:visibility_detector/visibility_detector.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../main.dart' show isTv;
import '../../../music/services/music_prefetch_network_policy.dart';
import '../../../network/activity_instance_route.dart';
import '../../../network/http_request_cancellation.dart';
import '../../../network/network_proxy.dart';
import '../../../player/models/backend_playback.dart';
import '../../../player/states/player.dart';
import '../../../player/states/video_player.dart';
import '../../../service.dart';
import '../../../settings/models/instance_activity_preferences.dart';
import '../../../settings/states/settings.dart';
import '../../models/video.dart';
import '../../models/watch_video_selection.dart';

/// Observes only publicly listed cards using the standard Watch action.
class WatchPausedVideoCard extends StatelessWidget {
  const WatchPausedVideoCard({
    super.key,
    required this.original,
    required this.entry,
    required this.child,
  });

  final Video? original;
  final Video? entry;
  final Widget child;

  static _WatchCardPreview? _pending;
  static final _clock = Stopwatch()..start();
  static Duration _nextAttempt = Duration.zero;

  static void confirm(
      BuildContext context, Video? original, WatchVideoSelection selection) {
    final preview = _pending;
    if (preview == null) return;
    // Use the mounted card occurrence, not the identity of a feed object
    // recreated by a harmless rebuild of the same public row.
    final card = context.findAncestorStateOfType<_VisibleWatchCardState>();
    if (identical(card?._preview, preview) &&
        card?.widget.original.videoId == original?.videoId &&
        identical(preview.route, ModalRoute.of(context)) &&
        preview.mayStart() &&
        preview.confirm(selection)) {
      return;
    } else if (!preview.confirmed) {
      watchPausedStage('confirm', 'cardOrMetadataChanged');
      preview.close('anotherSelection');
    }
  }

  @override
  Widget build(BuildContext context) {
    final video = entry;
    if (kIsWeb ||
        isTv ||
        defaultTargetPlatform != TargetPlatform.android ||
        original == null ||
        video == null ||
        !video.canRoutePublicly ||
        video.filtered ||
        video.isUpcoming == true ||
        video.liveNow == true ||
        video.isShort ||
        video.musicMetadata != null ||
        video.downloadPlaybackOnly ||
        !context.select((SettingsCubit? settings) =>
            settings?.state.preloadPausedVideo == true &&
            settings?.state.autoplayVideoOnLoad == true)) {
      return child;
    }
    return _VisibleWatchCard(original: original!, video: video, child: child);
  }
}

class _VisibleWatchCard extends StatefulWidget {
  const _VisibleWatchCard({
    required this.original,
    required this.video,
    required this.child,
  });

  final Video original;
  final Video video;
  final Widget child;

  @override
  State<_VisibleWatchCard> createState() => _VisibleWatchCardState();
}

class _VisibleWatchCardState extends State<_VisibleWatchCard> {
  final _visibilityKey = UniqueKey();
  Timer? _dwell;
  _WatchCardPreview? _preview;
  bool _visible = false;
  bool _enabled = false;

  @override
  void didUpdateWidget(covariant _VisibleWatchCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.video != widget.video) _retire();
  }

  void _retire() {
    _dwell?.cancel();
    _dwell = null;
    if (_preview?.confirmed != true) _preview?.close('cardRetired');
    _preview = null;
  }

  void _visibilityChanged(VisibilityInfo info) {
    if (!mounted) return;
    _visible = info.visibleFraction >= 0.85;
    if (!_visible) {
      _retire();
    } else if (_enabled && _dwell == null) {
      _dwell = Timer(const Duration(milliseconds: 450), () {
        _dwell = null;
        if (mounted && _visible && _enabled) _start();
      });
    }
  }

  void _start() {
    if (WatchPausedVideoCard._pending != null ||
        WatchPausedVideoCard._clock.elapsed <
            WatchPausedVideoCard._nextAttempt) {
      return;
    }
    final app = context.read<AppCubit?>();
    final player = context.read<PlayerCubit?>();
    final settings = context.read<SettingsCubit?>();
    final route = ModalRoute.of(context);
    if (app == null || player == null || settings == null || route == null) {
      return;
    }
    final routes = _enclosingRoutes(route).toList(growable: false);
    final scrolling = [
      for (final axis in Axis.values)
        if (Scrollable.maybeOf(context, axis: axis) case final scroll?)
          scroll.position.isScrollingNotifier,
    ];
    final api = service;
    final owner = db;
    final appState = app.state;
    final session = api.sessionRevision;
    final proxy = NetworkProxy.instance;
    final proxyRevision = proxy.revision;
    final routeRevision = InstanceActivityPreferences.revision;
    final preference = routeRevision.value;
    final wifi = player.musicPrefetchNetworkPolicy.wifiAvailable;
    final candidate = widget.video;
    final prefs = _playbackPreferences(settings);

    bool consent() =>
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        wifi.value &&
        !app.isClosed &&
        !player.isClosed &&
        !settings.isClosed &&
        settings.state.preloadPausedVideo &&
        settings.state.autoplayVideoOnLoad &&
        _playbackPreferences(settings) == prefs &&
        !app.state.globalLoading &&
        !app.state.sessionRecoveryRequired &&
        app.state.server == appState.server &&
        app.state.sessionRevision == appState.sessionRevision &&
        app.state.profileId == appState.profileId &&
        app.state.server != null &&
        identical(db, owner) &&
        owner.profileId == appState.profileId &&
        identical(api, service) &&
        api.sessionRevision == session &&
        proxy.revision == proxyRevision &&
        proxy.nativePolicyReady &&
        routeRevision.value == preference;

    bool mayStart() =>
        mounted &&
        _visible &&
        _enabled &&
        routes.every((route) => route.isCurrent) &&
        scrolling.every((position) => !position.value) &&
        player.state.isHidden &&
        !player.state.isPip &&
        !player.state.isClosing &&
        consent();

    if (!mayStart()) return;
    try {
      if (owner.getVideoProgress(candidate.videoId) > 0 ||
          owner.getDownloadByVideoId(candidate.videoId)?.playbackProvenance !=
              null) {
        return;
      }
    } catch (_) {
      return;
    }
    final preview = _WatchCardPreview(route, consent, mayStart);
    _preview = WatchPausedVideoCard._pending = preview;
    WatchPausedVideoCard._nextAttempt =
        WatchPausedVideoCard._clock.elapsed + const Duration(seconds: 12);
    preview.watch([wifi, proxy.changes, routeRevision, ...scrolling],
        [app.stream, settings.stream, player.stream]);
    unawaited(preview.prepare(candidate.videoId, player, settings));
  }

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    _enabled = route != null &&
        _enclosingRoutes(route).every((route) => route.isCurrent) &&
        TickerMode.of(context);
    if (!_enabled) _retire();
    return VisibilityDetector(
        key: _visibilityKey,
        onVisibilityChanged: _visibilityChanged,
        child: widget.child);
  }

  @override
  void dispose() {
    VisibilityDetectorController.instance.forget(_visibilityKey);
    _retire();
    super.dispose();
  }
}

Iterable<ModalRoute<dynamic>> _enclosingRoutes(
    ModalRoute<dynamic> route) sync* {
  ModalRoute<dynamic>? current = route;
  while (current != null) {
    yield current;
    final navigator = current.navigator;
    current = navigator == null ? null : ModalRoute.of(navigator.context);
  }
}

Object _playbackPreferences(SettingsCubit settings) {
  final state = settings.state;
  return (
    state.useDash,
    state.rememberVideoQuality,
    state.lastVideoQuality,
    state.rememberSubtitles,
    state.lastSubtitles,
    state.subtitlesBackground,
    state.subtitleSize
  );
}

class _WatchCardPreview {
  final ModalRoute<dynamic> route;
  final bool Function() consent;
  final bool Function() mayStart;
  final _cancellation = HttpRequestCancellation();
  final _listeners = <VoidCallback>[];
  final _subscriptions = <StreamSubscription<Object?>>[];
  WatchPreparedSelection? ticket;
  Timer? _metadataExpiry;
  Timer? _decoderExpiry;
  bool confirmed = false;
  bool _closed = false;

  _WatchCardPreview(this.route, this.consent, this.mayStart);

  bool get _current => !_closed && (confirmed ? consent() : mayStart());

  bool confirm(WatchVideoSelection selection) {
    final prepared = ticket;
    if (prepared == null || !prepared.confirm(selection)) return false;
    confirmed = true;
    // A matching tap owns a short foreground handoff. A card expiry must not
    // drop a quiescent ready decoder in the middle of this exact navigation.
    // Native still enforces the independent hard preparation/hold windows.
    _metadataExpiry?.cancel();
    _metadataExpiry =
        Timer(prepared.remainingLifetime, () => close('handoffExpired'));
    if (prepared.decoderReady) _decoderExpiry?.cancel();
    return true;
  }

  void watch(List<Listenable> gates, List<Stream<Object?>> streams) {
    void invalidate() {
      if (!_current) close('admissionChanged');
    }

    for (final gate in gates) {
      gate.addListener(invalidate);
      _listeners.add(() => gate.removeListener(invalidate));
    }
    _subscriptions
        .addAll(streams.map((stream) => stream.listen((_) => invalidate())));
    final lifecycle = AppLifecycleListener(onStateChange: (_) => invalidate());
    _listeners.add(lifecycle.dispose);
    final routeCheck =
        Timer.periodic(const Duration(milliseconds: 150), (_) => invalidate());
    _listeners.add(routeCheck.cancel);
  }

  Future<void> prepare(
      String videoId, PlayerCubit player, SettingsCubit settings) async {
    try {
      final api = service;
      final owner = db;
      if (!await PlaybackCache.pausedPlaybackNetworkAllowed() || !_current) {
        watchPausedStage('card', 'networkOrRouteDeclined');
        return;
      }
      final activity = await ActivityInstanceRoute.resolve(
          owner, InstanceActivity.video,
          publicContent: true,
          recentlyFailed: api.backendHealth.hasRecentInstanceStartupFailure);
      final request = BackendPlayback(activity.primary,
          activityRoute: activity.requiresScopedPlayback ? activity : null);
      if (!_current ||
          !activity.hasCurrentPreference ||
          !request.isAdmitted(owner)) {
        watchPausedStage('card', 'accountDeclined');
        return;
      }
      watchPausedStage('card', 'metadataRequested');
      final metadata = await api.readWatchPreviewMetadata(
          videoId, request, _cancellation,
          isCurrent: () => _current && activity.hasCurrentPreference,
          networkAllowed: PlaybackCache.pausedPlaybackNetworkAllowed);
      if (metadata == null || !_current) {
        watchPausedStage('card', 'metadataDeclined');
        return;
      }
      final video = metadata.video;
      bool consentCurrent() =>
          !_closed && consent() && activity.hasCurrentPreference;
      final prepared = WatchPreparedSelection(video, request, consentCurrent,
          reusableFor: metadata.remaining);
      ticket = prepared;
      _metadataExpiry =
          Timer(prepared.remainingLifetime, () => close('metadataExpired'));
      watchPausedStage('card', 'metadataAvailable');
      var decoderAllocated = false;
      final decoder = await WatchPausedDecoder.prepare(video, player, settings,
          isCurrent: () =>
              _current &&
              prepared.isCurrent &&
              (!confirmed || decoderAllocated),
          consent: () => prepared.isCurrent,
          onAllocated: (decoder) {
            decoderAllocated = true;
            prepared.attachDecoder(decoder);
            // Native bounds all speculative work to eight seconds. Only its
            // real frame-ready transition quiesces the media connection and
            // permits a fresh, bounded quiet selection window.
            _decoderExpiry = Timer(const Duration(seconds: 8), () {
              watchPausedStage('retire', 'prepareExpired');
              prepared.retireDecoder();
            });
          });
      _decoderExpiry?.cancel();
      if (decoder != null && decoder.isReady && _current) {
        if (confirmed) return;
        _decoderExpiry = Timer(const Duration(seconds: 7), () {
          watchPausedStage('retire', 'readyExpired');
          prepared.retireDecoder();
        });
      } else {
        prepared.retireDecoder();
      }
    } catch (_) {
      watchPausedStage('card', 'prepareFailed');
      ticket?.retireDecoder();
    } finally {
      // An optional decoder miss still leaves already admitted metadata for
      // this exact card until its independent local expiry.
      if (ticket == null || !_current) close('noCurrentMetadata');
    }
  }

  void close(String reason) {
    if (_closed) return;
    _closed = true;
    watchPausedStage('retire', reason);
    if (identical(WatchPausedVideoCard._pending, this)) {
      WatchPausedVideoCard._pending = null;
    }
    _metadataExpiry?.cancel();
    _decoderExpiry?.cancel();
    _cancellation.cancel();
    for (final remove in _listeners) {
      remove();
    }
    for (final stream in _subscriptions) {
      unawaited(stream.cancel());
    }
    ticket?.close();
  }
}
