import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, ValueNotifier, defaultTargetPlatform, listEquals;
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../main.dart' show isTv;
import '../../../network/network_proxy.dart';
import '../../../player/models/local_music_playback.dart';
import '../../../player/models/music_selection_feedback.dart';
import '../../../player/models/music_startup_priority.dart';
import '../../../player/states/player.dart';
import '../../../service.dart';
import '../../../settings/models/instance_activity_preferences.dart';
import '../../../settings/states/settings.dart';
import '../../../videos/models/video.dart';
import '../../services/browse_music_opening.dart';
import '../../services/music_prefetch_network_policy.dart';
import '../../services/music_queue_preparation.dart';
import '../../services/music_video_match.dart';

/// Registers a visible public row for the current route's metadata preload.
class MusicBrowsePreload extends StatelessWidget {
  const MusicBrowsePreload({
    super.key,
    required this.song,
    required this.index,
    required this.child,
    this.likelySearchResult = false,
    this.allowPreload = true,
    this.occurrence,
    this.isCurrent,
  });

  final Video song;
  final int index;
  final Widget child;
  final bool likelySearchResult;
  final bool allowPreload;
  final MusicSelectionOccurrence? occurrence;
  final bool Function()? isCurrent;

  int _budget(SettingsCubit? settings) {
    if (settings == null ||
        settings.isClosed ||
        !settings.state.preloadMusicWhileBrowsing) {
      return 0;
    }
    final count = settings.state.musicQueuePrefetchCount;
    return count <= 1 ? count : (isTv ? 1 : 2);
  }

  bool _uncovered(PlayerCubit? player) =>
      player == null ||
      (!player.isClosed &&
          !player.state.isPip &&
          (player.state.isHidden || player.state.isMini) &&
          player.state.currentlyPlaying?.videoId != song.videoId &&
          player.state.offlineCurrentlyPlaying?.videoId != song.videoId);

  @override
  Widget build(BuildContext context) {
    if (isLocalMusicPlaybackId(song.videoId) ||
        song.explicitMusicDownload != null ||
        song.downloadPlaybackOnly ||
        !song.canRoutePublicly ||
        song.musicMetadata == null ||
        song.playbackSourceId != null ||
        !automaticMusicCandidate(song) ||
        context.select(_budget) == 0) {
      return child;
    }
    final settings = context.read<SettingsCubit>();
    final app = context.read<AppCubit?>();
    final (server, sessionRevision, profile, loading, recovery) =
        context.select((AppCubit? app) => (
              app?.state.server,
              app?.state.sessionRevision,
              app?.state.profileId,
              app?.state.globalLoading,
              app?.state.sessionRecoveryRequired
            ));
    final route = ModalRoute.of(context);
    if (app == null || route == null || server == null) return child;
    final api = service;
    final revision = api.sessionRevision;
    final owner = db;
    final player = context.read<PlayerCubit?>();
    final feedback = player?.musicSelectionFeedback;
    final network = player?.musicPrefetchNetworkPolicy ??
        MusicPrefetchNetworkPolicy.instance;
    // A tab's own route can still be current under a root dialog.
    final routes = <ModalRoute<dynamic>>[];
    ModalRoute<dynamic>? enclosing = route;
    while (enclosing != null) {
      routes.add(enclosing);
      final navigator = enclosing.navigator;
      enclosing = navigator == null ? null : ModalRoute.of(navigator.context);
    }
    final uncovered = context.select(_uncovered) && TickerMode.of(context);
    final screenAvailable = allowPreload &&
        loading == false &&
        recovery == false &&
        uncovered &&
        routes.every((route) => route.isCurrent);
    final positions = [
      for (final axis in Axis.values)
        if (Scrollable.maybeOf(context, axis: axis) case final scroll?)
          scroll.position,
    ];

    bool consent() =>
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        network.value == MusicPrefetchAdmission.allowed &&
        _budget(settings) > 0 &&
        !app.isClosed &&
        !app.state.globalLoading &&
        !app.state.sessionRecoveryRequired &&
        app.state.server == server &&
        app.state.sessionRevision == sessionRevision &&
        app.state.profileId == profile &&
        identical(service, api) &&
        api.sessionRevision == revision &&
        identical(db, owner) &&
        owner.profileId == profile &&
        !owner.musicHistoryRecordingPaused;

    bool canHandoff() {
      if (!consent() || player?.isClosed == true) return false;
      final selection = feedback?.value;
      return selection != null &&
          !selection.failed &&
          (selection.occurrence.entry?.videoId == song.videoId ||
              selection.occurrence == occurrence);
    }

    _OpeningAdmission? opening;
    if (player != null &&
        context.select((SettingsCubit settings) =>
            settings.state.canPreloadMusicOpeningsWhileBrowsing)) {
      final wifi = network.wifiAvailable;
      final rolling = player.musicQueuePreparationStatuses;
      bool openingConsent() =>
          consent() &&
          wifi.value &&
          !player.isClosed &&
          settings.state.canPreloadMusicOpeningsWhileBrowsing;
      opening = (
        consent: openingConsent,
        decoderConsent: () =>
            openingConsent() && settings.state.preloadPausedMusic,
        prepareDecoder: player.prepareBrowseMusicAudio,
        companionConsent: () =>
            openingConsent() &&
            settings.state.canPreloadMusicCompanionOpeningsWhileBrowsing,
        allowed: () =>
            openingConsent() &&
            !MusicStartupPriority.active.value &&
            !player.isMusicPlaybackLoading &&
            !player.state.recoveringPlayback &&
            !player.state.isClosing &&
            !rolling.value.values.any((status) =>
                status == MusicPreparationStatus.queued ||
                status == MusicPreparationStatus.preparing),
        gates: [wifi, rolling, MusicStartupPriority.active],
        changes: [settings.stream, app.stream, player.stream],
      );
    }

    return _BrowseRow(
      view: _views[route] ??= _BrowseView(),
      song: song,
      index: index,
      likelySearchResult: likelySearchResult,
      api: api,
      session: (owner, api, revision, profile, sessionRevision, server),
      budget: () => _budget(settings),
      screenAvailable: screenAvailable,
      allowed: () =>
          screenAvailable &&
          consent() &&
          !MusicStartupPriority.active.value &&
          _uncovered(player) &&
          feedback?.value == null &&
          routes.every((route) => route.isCurrent),
      sourceCurrent: isCurrent,
      canHandoff: canHandoff,
      opening: opening,
      positions: positions,
      gates: [
        network,
        MusicStartupPriority.active,
        if (feedback != null) feedback,
      ],
      child: child,
    );
  }
}

final _views = Expando<_BrowseView>();
final _windows = Expando<_PreloadWindow>();

typedef _OpeningAdmission = ({
  bool Function() consent,
  bool Function() decoderConsent,
  VoidCallback? Function(BrowseMusicDecoderOffer,
      {required bool Function() visible,
      required bool Function() consent}) prepareDecoder,
  bool Function() companionConsent,
  bool Function() allowed,
  List<Listenable> gates,
  List<Stream<Object?>> changes,
});

class _BrowseRow extends StatefulWidget {
  const _BrowseRow({
    required this.view,
    required this.song,
    required this.index,
    required this.likelySearchResult,
    required this.api,
    required this.session,
    required this.budget,
    required this.screenAvailable,
    required this.allowed,
    required this.sourceCurrent,
    required this.canHandoff,
    required this.opening,
    required this.positions,
    required this.gates,
    required this.child,
  });

  final _BrowseView view;
  final Video song;
  final int index;
  final bool likelySearchResult;
  final Service api;
  final Object session;
  final int Function() budget;
  final bool screenAvailable;
  final bool Function() allowed;
  final bool Function()? sourceCurrent;
  final bool Function() canHandoff;
  final _OpeningAdmission? opening;
  final List<ScrollPosition> positions;
  final List<Listenable> gates;
  final Widget child;

  @override
  State<_BrowseRow> createState() => _BrowseRowState();
}

class _BrowseRowState extends State<_BrowseRow> {
  final _visibility = UniqueKey();
  double _fraction = 0;
  bool _focused = false;
  bool _hovered = false;

  bool get _visible => _fraction >= 2 / 3;
  bool get _admitted =>
      mounted && _visible && (!isTv || _focused) && widget.allowed();
  bool get _leadingSearchResult => widget.likelySearchResult && _fraction == 1;
  bool get _openingAnchor =>
      !isTv && (widget.likelySearchResult || widget.index == 0);

  bool get _earlyOpening =>
      (_fastIntent || (_openingAnchor && _fraction == 1)) &&
      widget.opening?.allowed() == true;

  bool get _earlyCandidate => _fastIntent || _earlyOpening;

  @override
  void initState() {
    super.initState();
    // Deliver the leading card's first visibility report after layout. The
    // detector can otherwise batch it until after a prompt tap. A hidden
    // page or a route in motion still cannot spend the viewport allowance.
    if (_openingAnchor && widget.opening != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            !_visible &&
            widget.allowed() &&
            widget.opening?.allowed() == true) {
          VisibilityDetectorController.instance.notifyNow();
        }
      });
    }
  }

  bool get _fastIntent => isTv
      ? _focused
      : _leadingSearchResult ||
          ((_focused || _hovered) &&
              switch (defaultTargetPlatform) {
                TargetPlatform.linux ||
                TargetPlatform.macOS ||
                TargetPlatform.windows =>
                  true,
                _ => false,
              });
  int get _priority => _focused
      ? 0
      : _hovered
          ? 1
          : _leadingSearchResult
              ? 2
              : 3;

  @override
  void didUpdateWidget(_BrowseRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_visible) return;
    if (oldWidget.view != widget.view ||
        !listEquals(oldWidget.positions, widget.positions) ||
        !listEquals(oldWidget.gates, widget.gates)) {
      oldWidget.view.remove(this, oldWidget);
      widget.view.add(this);
    } else if (oldWidget.song.videoId != widget.song.videoId ||
        oldWidget.session != widget.session) {
      widget.view.viewportChanged();
    } else if (oldWidget.screenAvailable != widget.screenAvailable) {
      widget.view._gateChanged();
    } else if (oldWidget.likelySearchResult != widget.likelySearchResult ||
        oldWidget.index != widget.index) {
      widget.view.priorityChanged();
    } else {
      widget.view.schedule();
    }
  }

  @override
  void dispose() {
    if (_visible) widget.view.remove(this, widget);
    VisibilityDetectorController.instance.forget(_visibility);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final focus = Focus(
      skipTraversal: true,
      canRequestFocus: false,
      includeSemantics: false,
      onFocusChange: (focused) {
        _focused = focused;
        if (!_visible) return;
        if (isTv) {
          widget.view.viewportChanged();
        } else {
          widget.view.priorityChanged();
        }
      },
      child: widget.child,
    );
    return VisibilityDetector(
      key: _visibility,
      onVisibilityChanged: (info) {
        final wasVisible = _visible;
        final wasEarly = _earlyCandidate;
        _fraction = info.visibleFraction;
        if (wasVisible == _visible) {
          if (_visible && wasEarly != _earlyCandidate) {
            widget.view.priorityChanged();
          }
          return;
        }
        if (_visible) {
          widget.view.add(this);
        } else {
          widget.view.remove(this, widget);
        }
      },
      child: isTv
          ? focus
          : MouseRegion(
              opaque: false,
              onEnter: (_) => _hover(true),
              onExit: (_) => _hover(false),
              child: focus),
    );
  }

  void _hover(bool hovered) {
    _hovered = hovered;
    if (_visible) widget.view.priorityChanged();
  }
}

/// All visible shelves on a route share one dwell and one viewport allowance.
/// A settled viewport can spend its allowance on a focused row, then on fully
/// visible rows in screen order. Offscreen rows never enter the candidate set.
class _BrowseView with WidgetsBindingObserver {
  final _rows = <_BrowseRowState>{};
  final _metadataAdmission = ValueNotifier(0);
  final _positions = <ScrollPosition, int>{};
  final _gates = <Listenable, int>{};
  final _tried = <String>{};
  final _vetoed = <_BrowseRowState>{};
  Timer? _fastDwell;
  Timer? _normalDwell;
  bool _fastReady = false;
  bool _fastOpeningOnly = false;
  bool _normalReady = false;
  bool _earlyDispatch = false;
  final _openingIds = <String>{};
  final _openings = <BrowseMusicOpeningRequest>{};
  VoidCallback? _releaseDecoder;
  bool _queued = false;
  bool _running = false;
  int _generation = 0;
  int _priorityRevision = 0;
  int _spent = 0;

  bool get _scrolling =>
      _positions.keys.any((p) => p.isScrollingNotifier.value);
  int get _allowance => _rows.firstOrNull?.widget.budget() ?? 0;

  void add(_BrowseRowState row) {
    if (_rows.isEmpty) WidgetsBinding.instance.addObserver(this);
    _rows.add(row);
    for (final position in row.widget.positions) {
      _positions.update(position, (count) => count + 1, ifAbsent: () {
        position.addListener(viewportChanged);
        position.isScrollingNotifier.addListener(viewportChanged);
        return 1;
      });
    }
    for (final gate in row.widget.gates) {
      _gates.update(gate, (count) => count + 1, ifAbsent: () {
        gate.addListener(_gateChanged);
        return 1;
      });
    }
    viewportChanged();
  }

  void remove(_BrowseRowState row, _BrowseRow widget) {
    _rows.remove(row);
    for (final position in widget.positions) {
      if (_positions[position] == 1) {
        position.removeListener(viewportChanged);
        position.isScrollingNotifier.removeListener(viewportChanged);
        _positions.remove(position);
      } else {
        _positions.update(position, (count) => count - 1);
      }
    }
    for (final gate in widget.gates) {
      if (_gates[gate] == 1) {
        gate.removeListener(_gateChanged);
        _gates.remove(gate);
      } else {
        _gates.update(gate, (count) => count - 1);
      }
    }
    if (_rows.isEmpty) WidgetsBinding.instance.removeObserver(this);
    viewportChanged();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      for (final opening in _openings) {
        if (opening.usesCompanion) opening.cancel();
      }
    }
    _gateChanged();
  }

  void viewportChanged() {
    _spent = 0;
    _earlyDispatch = false;
    _openingIds.clear();
    _tried.clear();
    _gateChanged();
  }

  void _gateChanged() {
    _generation++;
    _metadataAdmission.value++;
    _vetoed.clear();
    _restartDwell();
  }

  void priorityChanged() {
    _priorityRevision++;
    _restartDwell();
  }

  void _restartDwell() {
    _releaseDecoder?.call();
    for (final request in _openings) {
      request.leaveViewport();
    }
    _cancelDwell();
    schedule();
  }

  void _cancelDwell() {
    _fastDwell?.cancel();
    _fastDwell = null;
    _normalDwell?.cancel();
    _normalDwell = null;
    _fastReady = false;
    _fastOpeningOnly = false;
    _normalReady = false;
  }

  bool _eligible(_BrowseRowState row) =>
      row.widget.budget() > _spent &&
      !_tried.contains(row.widget.song.videoId) &&
      !_vetoed.contains(row) &&
      row._admitted;

  bool _hasDispatchRoom(_BrowseRowState row) =>
      (_windows[row.widget.api]?.hasRoom ?? true) && _eligible(row);

  bool _dwelled(_BrowseRowState row) =>
      _normalReady ||
      (_fastReady &&
          !_earlyDispatch &&
          (_fastOpeningOnly ? row._earlyOpening : row._fastIntent));

  void _startDecoder(BrowseMusicDecoderOffer offer, _OpeningAdmission opening,
      bool Function() admitted) {
    bool consent() =>
        opening.decoderConsent() &&
        (offer.source.mediaCompanions == null || opening.companionConsent());
    if (_releaseDecoder != null || !admitted() || !consent()) return;
    final release =
        opening.prepareDecoder(offer, visible: admitted, consent: consent);
    if (release == null) return;
    final gates = [
      ...opening.gates,
      playbackHistoryRevision,
      NetworkProxy.instance.changes,
      InstanceActivityPreferences.revision,
    ];
    void checkDecoder() {
      if (!consent() || !admitted() || !offer.isAdmitted(offer.video)) {
        _releaseDecoder?.call();
      }
    }

    for (final gate in gates) {
      gate.addListener(checkDecoder);
    }
    final changes = [
      for (final stream in opening.changes)
        stream.listen((_) => checkDecoder()),
    ];
    // Native preparation has a separate timeout before the Ready lifetime.
    // Keep the admission observers through both bounded windows.
    final expiry =
        Timer(const Duration(seconds: 10), () => _releaseDecoder?.call());
    _releaseDecoder = () {
      _releaseDecoder = null;
      expiry.cancel();
      for (final gate in gates) {
        gate.removeListener(checkDecoder);
      }
      for (final subscription in changes) {
        unawaited(subscription.cancel());
      }
      release();
    };
  }

  void _startOpening(
      Video metadata, _OpeningAdmission opening, bool Function() isCurrent) {
    bool admitted() => isCurrent() && opening.allowed();
    if (!admitted()) return;
    final request = BrowseMusicOpening.instance.start(metadata,
        isCurrent: admitted,
        consent: opening.consent,
        companionConsent: opening.companionConsent,
        onBuffered: opening.decoderConsent()
            ? (offer) => _startDecoder(offer, opening, admitted)
            : null,
        shareVerification: true);
    if (request == null) return;
    _openings.add(request);

    void checkAdmission() {
      if (!opening.consent() ||
          (request.usesCompanion && !opening.companionConsent())) {
        request.cancel();
      } else if (!admitted()) {
        request.leaveViewport();
      }
    }

    for (final gate in opening.gates) {
      gate.addListener(checkAdmission);
    }
    final subscriptions = [
      for (final change in opening.changes)
        change.listen((_) => checkAdmission()),
    ];
    unawaited(request.released.whenComplete(() {
      _openings.remove(request);
      for (final gate in opening.gates) {
        gate.removeListener(checkAdmission);
      }
      for (final subscription in subscriptions) {
        unawaited(subscription.cancel());
      }
    }));
  }

  void schedule() {
    if (_spent >= _allowance || _scrolling || !_rows.any(_hasDispatchRoom)) {
      _cancelDwell();
      return;
    }
    if (!_normalReady) {
      _normalDwell ??= Timer(const Duration(milliseconds: 750), () {
        _normalDwell = null;
        _normalReady = true;
        schedule();
      });
    }
    if (!_normalReady &&
        !_fastReady &&
        !_earlyDispatch &&
        _rows.any((row) => row._earlyCandidate && _hasDispatchRoom(row))) {
      // Only an opted-in Wi-Fi opening can use the shorter first slot.
      // Keep the normal browsing timers and budgets for all other rows.
      final opening =
          _rows.any((row) => row._earlyOpening && _hasDispatchRoom(row));
      _fastDwell ??= Timer(Duration(milliseconds: opening ? 100 : 300), () {
        _fastDwell = null;
        _fastOpeningOnly = opening;
        _fastReady = !opening ||
            _rows.any((row) => row._earlyOpening && _hasDispatchRoom(row));
        schedule();
      });
    }
    if (_running ||
        _queued ||
        !_rows.any((row) => _dwelled(row) && _eligible(row))) {
      return;
    }
    _queued = true;
    // Visibility and route notifications can also arrive during a build.
    scheduleMicrotask(() {
      _queued = false;
      if (!_scrolling && _rows.any((row) => _dwelled(row) && _eligible(row))) {
        unawaited(_prepare());
      }
    });
  }

  Future<void> _prepare() async {
    _running = true;
    try {
      final generation = _generation;
      final priority = _priorityRevision;
      bool rankingCurrent() =>
          generation == _generation && priority == _priorityRevision;
      // A scroll jump can happen between batched visibility reports.
      VisibilityDetectorController.instance.notifyNow();
      if (!rankingCurrent() || _scrolling) return;
      final candidates = [
        for (final row in _rows)
          if (_dwelled(row) && _eligible(row))
            if (row.context.findRenderObject() case final RenderBox box)
              (row: row, top: box.localToGlobal(Offset.zero).dy),
      ]..sort((a, b) {
          final priority = a.row._priority.compareTo(b.row._priority);
          if (priority != 0) return priority;
          final fraction = b.row._fraction.compareTo(a.row._fraction);
          if (fraction != 0) return fraction;
          final top = a.top.compareTo(b.top);
          return top == 0
              ? a.row.widget.index.compareTo(b.row.widget.index)
              : top;
        });
      if (candidates.isEmpty) {
        _cancelDwell();
        return;
      }
      for (final (:row, top: _) in candidates) {
        if (!rankingCurrent() || _spent >= _allowance) break;
        if (!_dwelled(row) || !_eligible(row)) continue;
        final widget = row.widget;
        final window = _windows[widget.api] ??= _PreloadWindow();
        bool stillVisible() =>
            generation == _generation &&
            _rows.contains(row) &&
            row._admitted &&
            row.widget.song.videoId == widget.song.videoId &&
            row.widget.session == widget.session &&
            !_scrolling;
        while (true) {
          final active = window.active;
          if (active == null) break;
          await active;
          if (!rankingCurrent() || !stillVisible()) break;
        }
        if (!rankingCurrent()) break;
        if (!stillVisible() || !_dwelled(row) || !_eligible(row)) continue;
        if (!window.hasRoom) break;
        // A caller may validate an entire source playlist. Check only when the
        // ranked candidate is ready to run, and retire a vetoed occurrence until
        // the viewport or admission gates change.
        bool current() {
          if (!stillVisible() || _vetoed.contains(row)) return false;
          if (row.widget.sourceCurrent?.call() != false) return true;
          _vetoed.add(row);
          return false;
        }

        if (!current()) continue;
        // A cache hit or a recent miss never calls onDispatch. Try the next
        // visible candidate without spending this viewport's allowance.
        final active = Completer<void>();
        window.active = active.future;
        final opening = widget.opening;
        try {
          await widget.api.preloadMusicMetadata(widget.song,
              isCurrent: current,
              admissionChanges: _metadataAdmission,
              onPrepared: opening != null &&
                      opening.allowed() &&
                      _openingIds.length < _allowance &&
                      _openingIds.add(widget.song.videoId)
                  ? (metadata, _) {
                      if (!rankingCurrent() || !current()) return;
                      _startOpening(metadata, opening,
                          () => rankingCurrent() && stillVisible());
                    }
                  : null,
              canHandoff: widget.canHandoff, onDispatch: () {
            VisibilityDetectorController.instance.notifyNow();
            if (!rankingCurrent() ||
                !current() ||
                !_dwelled(row) ||
                row.widget.budget() <= _spent ||
                !window.reserve()) {
              return false;
            }
            _spent++;
            if (!_normalReady) _earlyDispatch = true;
            _tried.add(widget.song.videoId);
            return true;
          });
          if (rankingCurrent() && stillVisible() && !_vetoed.contains(row)) {
            _tried.add(widget.song.videoId);
          }
        } finally {
          window.active = null;
          active.complete();
        }
      }
    } finally {
      _running = false;
      schedule();
    }
  }
}

// Only one browse lookup runs across routes and shelves. Count actual metadata
// dispatches here, after the service has ruled out prepared and local details.
class _PreloadWindow {
  final _clock = Stopwatch()..start();
  final _starts = <Duration>[];
  Future<void>? active;

  bool get hasRoom {
    final now = _clock.elapsed;
    _starts.removeWhere((t) => now - t >= const Duration(minutes: 1));
    return _starts.length < 6;
  }

  bool reserve() {
    if (!hasRoom) return false;
    _starts.add(_clock.elapsed);
    return true;
  }
}
