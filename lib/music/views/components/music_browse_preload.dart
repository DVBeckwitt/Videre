import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../main.dart' show isTv;
import '../../../player/models/local_music_playback.dart';
import '../../../player/states/player.dart';
import '../../../settings/states/settings.dart';
import '../../../videos/models/video.dart';
import '../../services/music_prefetch_network_policy.dart';
import '../../services/music_video_match.dart';

/// Only leading public results (or the focused song on TV) are candidates.
/// The service verifies the source and loads only recording metadata.
class MusicBrowsePreload extends StatelessWidget {
  const MusicBrowsePreload({
    super.key,
    required this.song,
    required this.index,
    required this.child,
    this.isCurrent,
  });

  final Video song;
  final int index;
  final Widget child;
  final bool Function()? isCurrent;

  bool _enabled(SettingsCubit? settings) =>
      settings != null &&
      !settings.isClosed &&
      settings.state.preloadMusicWhileBrowsing &&
      settings.state.musicQueuePrefetchCount > (isTv ? 0 : index);

  bool _uncovered(PlayerCubit? player) =>
      player == null ||
      (!player.isClosed &&
          !player.state.isPip &&
          (player.state.isHidden || player.state.isMini) &&
          player.state.currentlyPlaying?.videoId != song.videoId &&
          player.state.offlineCurrentlyPlaying?.videoId != song.videoId);

  @override
  Widget build(BuildContext context) {
    if ((!isTv && index >= 2) ||
        isLocalMusicPlaybackId(song.videoId) ||
        song.explicitMusicDownload != null ||
        song.downloadPlaybackOnly ||
        !song.canRoutePublicly ||
        song.musicMetadata == null ||
        song.playbackSourceId != null ||
        !automaticMusicCandidate(song) ||
        !context.select(_enabled)) {
      return child;
    }
    final settings = context.read<SettingsCubit>();
    final app = context.watch<AppCubit?>();
    if (app == null) return child;
    final session = app.state;
    final api = service;
    final revision = api.sessionRevision;
    final owner = db;
    final player = context.read<PlayerCubit?>();
    final network = player?.musicPrefetchNetworkPolicy ??
        MusicPrefetchNetworkPolicy.instance;
    // A tab's own route can still be current under a root dialog.
    final routes = <ModalRoute<dynamic>>[];
    var route = ModalRoute.of(context);
    while (route != null) {
      routes.add(route);
      final navigator = route.navigator;
      route = navigator == null ? null : ModalRoute.of(navigator.context);
    }
    final uncovered = context.select(_uncovered) && TickerMode.of(context);
    final scrolling = [
      for (final axis in Axis.values)
        if (Scrollable.maybeOf(context, axis: axis) case final scroll?)
          scroll.position.isScrollingNotifier,
    ];

    bool allowed() =>
        uncovered &&
        _uncovered(player) &&
        player?.musicSelectionFeedback.value == null &&
        routes.every((route) => route.isCurrent) &&
        network.value == MusicPrefetchAdmission.allowed &&
        !scrolling.any((v) => v.value) &&
        _enabled(settings) &&
        !app.isClosed &&
        !app.state.globalLoading &&
        !app.state.sessionRecoveryRequired &&
        session.server != null &&
        app.state.server == session.server &&
        app.state.sessionRevision == session.sessionRevision &&
        identical(service, api) &&
        api.sessionRevision == revision &&
        identical(db, owner) &&
        owner.profileId == session.profileId &&
        app.state.profileId == session.profileId &&
        !owner.musicHistoryRecordingPaused &&
        isCurrent?.call() != false;

    return ListenableBuilder(
      listenable: Listenable.merge(
          [network, player?.musicSelectionFeedback, ...scrolling]),
      child: child,
      builder: (_, child) => _Dwell(
        song: song,
        allowed: allowed,
        session: (
          owner,
          api,
          revision,
          session.profileId,
          session.sessionRevision,
          session.server
        ),
        child: child!,
      ),
    );
  }
}

class _Dwell extends StatefulWidget {
  const _Dwell(
      {required this.song,
      required this.allowed,
      required this.session,
      required this.child});
  final Video song;
  final bool Function() allowed;
  final Object session;
  final Widget child;

  @override
  State<_Dwell> createState() => _DwellState();
}

class _DwellState extends State<_Dwell> with WidgetsBindingObserver {
  final _visibility = UniqueKey();
  bool _visible = false;
  bool _focused = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _schedule();

  @override
  void didUpdateWidget(_Dwell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session ||
        oldWidget.song.videoId != widget.song.videoId) {
      _cancel();
    }
    _schedule();
  }

  bool get _admitted =>
      mounted &&
      _visible &&
      (!isTv || _focused) &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      widget.allowed();

  void _cancel() {
    _timer?.cancel();
    _timer = null;
  }

  void _schedule() {
    if (!_admitted) {
      _cancel();
      return;
    }
    // Keep the completed timer as a token: unrelated rebuilds don't start
    // another lookup, and a row leaving the viewport retires pending work.
    _timer ??= Timer(const Duration(milliseconds: 750), () {
      final token = _timer;
      bool current() => identical(token, _timer) && _admitted;
      final window = _windows[service] ??= _PreloadWindow();
      unawaited(window.request(widget.song, current));
    });
  }

  @override
  void dispose() {
    _cancel();
    WidgetsBinding.instance.removeObserver(this);
    VisibilityDetectorController.instance.forget(_visibility);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => VisibilityDetector(
        key: _visibility,
        onVisibilityChanged: (info) {
          _visible = info.visibleFraction >= 2 / 3;
          _schedule();
        },
        child: !isTv
            ? widget.child
            : Focus(
                skipTraversal: true,
                canRequestFocus: false,
                includeSemantics: false,
                onFocusChange: (focused) {
                  _focused = focused;
                  _schedule();
                },
                child: widget.child),
      );
}

// Share a limit across shelves and routes. Never queue an entire screen.
final _windows = Expando<_PreloadWindow>();

class _PreloadWindow {
  final _clock = Stopwatch()..start();
  final _starts = <Duration>[];
  Completer<void>? _active;
  bool Function()? _waiting;

  Future<void> request(Video song, bool Function() current) async {
    if (!current()) return;
    if (_active case final active?) {
      if (_waiting?.call() == true) return;
      _waiting = current;
      await active.future;
      if (!identical(_waiting, current)) return;
      _waiting = null;
      if (!current()) return;
    }
    final now = _clock.elapsed;
    _starts.removeWhere((t) => now - t >= const Duration(minutes: 1));
    if (_starts.length >= 6) return;
    // Jumping to a different list position can hide a row without leaving
    // the scroll notifier active. Flush any batched visibility changes.
    VisibilityDetectorController.instance.notifyNow();
    if (!current()) return;
    _starts.add(now);
    final active = _active = Completer<void>();
    try {
      await service.preloadMusicMetadata(song, isCurrent: current);
    } finally {
      _active = null;
      active.complete();
    }
  }
}
