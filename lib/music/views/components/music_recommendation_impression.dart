import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../player/states/player.dart';
import '../../../recommendations/recommendation_service.dart';
import '../../../videos/models/db/progress.dart'
    show musicHistoryPrivacyRevision;
import '../../models/music_track.dart';

/// Counts an actual view on a Music shelf. A prefetched or offscreen card
/// must not influence the next ranking.
class MusicRecommendationImpression extends StatefulWidget {
  const MusicRecommendationImpression({
    super.key,
    required this.track,
    required this.isCurrent,
    required this.child,
  });

  final MusicTrack track;
  final bool Function() isCurrent;
  final Widget child;

  @override
  State<MusicRecommendationImpression> createState() => _ImpressionState();
}

class _ImpressionState extends State<MusicRecommendationImpression>
    with WidgetsBindingObserver {
  static final _batches = Expando<_ImpressionBatch>();
  final _key = UniqueKey();
  final _owner = db;
  late final _engine =
      RecommendationService.forProfile(_owner, _owner.profileId);
  late final _batch = _batches[_engine] ??= _ImpressionBatch(_engine);
  final _routes = <ModalRoute<dynamic>>[];
  final _positions = <ScrollPosition>[];
  AppCubit? _app;
  bool _uncovered = false;
  bool _visible = false;
  Timer? _timer;
  Object? _view;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    musicHistoryPrivacyRevision.addListener(_update);
    _engine.changes.addListener(_update);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _update();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routes.clear();
    var route = ModalRoute.of(context);
    while (route != null) {
      _routes.add(route);
      final navigator = route.navigator;
      route = navigator == null ? null : ModalRoute.of(navigator.context);
    }
    for (final position in _positions) {
      position.removeListener(_batch.onScroll);
    }
    _positions.clear();
    for (final axis in Axis.values) {
      final position = Scrollable.maybeOf(context, axis: axis)?.position;
      if (position != null) {
        _positions.add(position);
        position.addListener(_batch.onScroll);
      }
    }
  }

  Object? get _currentView {
    final app = _app;
    if (!mounted ||
        !_visible ||
        !_uncovered ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        _routes.any((route) => !route.isCurrent) ||
        app == null ||
        app.isClosed ||
        app.state.globalLoading ||
        app.state.sessionRecoveryRequired ||
        app.state.profileId != _engine.profileId ||
        !identical(db, _owner) ||
        !_engine.isCurrent ||
        _owner.musicHistoryRecordingPaused ||
        !widget.isCurrent()) {
      return null;
    }
    return (
      widget.track.videoId,
      app.state.sessionRevision,
      app.state.server,
      _engine.generation(RecommendationDomain.music),
      musicHistoryPrivacyRevision.value,
    );
  }

  bool _stillVisible(int revision) =>
      revision == _revision && _view != null && _view == _currentView;

  void _update() {
    final next = _currentView;
    if (next == _view) return;
    _view = next;
    _timer?.cancel();
    _batch.remove(this);
    final revision = ++_revision;
    if (next == null) return;
    _timer = Timer(const Duration(seconds: 1), () {
      if (_stillVisible(revision)) _batch.add(this, revision);
    });
  }

  @override
  void dispose() {
    _view = null;
    _timer?.cancel();
    _batch.remove(this);
    for (final position in _positions) {
      position.removeListener(_batch.onScroll);
    }
    _engine.changes.removeListener(_update);
    musicHistoryPrivacyRevision.removeListener(_update);
    WidgetsBinding.instance.removeObserver(this);
    VisibilityDetectorController.instance.forget(_key);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _app = context.watch<AppCubit?>();
    final covered = context.select((PlayerCubit? player) {
      final state = player?.state;
      return state != null &&
          (state.isPip ||
              (!state.isHidden && (!state.isMini || !state.isAudio)));
    });
    _uncovered = TickerMode.of(context) && !covered;
    _update();
    return VisibilityDetector(
      key: _key,
      onVisibilityChanged: (info) {
        final visible = info.visibleFraction >= 0.5;
        if (visible == _visible) return;
        _visible = visible;
        _update();
      },
      child: widget.child,
    );
  }
}

/// One local write per group of cards that came into view together.
class _ImpressionBatch {
  _ImpressionBatch(this.engine);

  final RecommendationService engine;
  final _pending = <_ImpressionState, int>{};
  Timer? _flushTimer;
  bool _scheduled = false;

  // Short scrolls away and back can fall inside a single detector interval.
  void onScroll() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      VisibilityDetectorController.instance.notifyNow();
    });
  }

  void add(_ImpressionState card, int revision) {
    _pending[card] = revision;
    _flushTimer ??= Timer(const Duration(milliseconds: 80), _flush);
  }

  void remove(_ImpressionState card) {
    if (_pending.remove(card) != null && _pending.isEmpty) {
      _flushTimer?.cancel();
      _flushTimer = null;
    }
  }

  void _flush() {
    _flushTimer = null;
    VisibilityDetectorController.instance.notifyNow();
    final cards = _pending.entries.toList(growable: false);
    _pending.clear();
    bool current(MapEntry<_ImpressionState, int> entry) =>
        entry.key._stillVisible(entry.value);
    if (!cards.any(current)) return;
    unawaited(engine.recordMusicImpressions(
      cards.where(current).map((entry) => entry.key.widget.track),
      expectedGeneration: engine.generation(RecommendationDomain.music),
      isCurrent: () => cards.any(current),
    ));
  }
}
