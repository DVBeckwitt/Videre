import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../videos/models/video.dart';
import '../../../videos/models/video_chapter.dart';
import 'fullscreen_video_zoom.dart';
import 'seek_preview.dart';

// Dart translation of Flow 565d1f7a (GPL-3.0): PlayerTapGestures.kt,
// DoubleTapSeekZones.kt and PlayerDragGestures.kt. Flutter's gesture arena
// leaves buttons, the transport slider and the other player gestures intact.
class FlowVideoGestures extends StatefulWidget {
  static const fineSeekLift = 56.0;
  static const fineSeekScale = 0.25;

  final Video? video;
  final List<VideoChapter> chapters;
  final Duration duration;
  final Duration Function() readPosition;
  final bool canSeek;
  final VoidCallback toggleControls;
  final VoidCallback togglePlayback;
  final VoidCallback rewind;
  final VoidCallback fastForward;
  final ValueChanged<Duration> seek;
  final ValueChanged<bool>? skipChapter;
  final VoidCallback? enterFullscreen;
  final VoidCallback? exitFullscreen;
  final Widget child;

  const FlowVideoGestures({
    super.key,
    required this.video,
    this.chapters = const [],
    required this.duration,
    required this.readPosition,
    required this.canSeek,
    required this.toggleControls,
    required this.togglePlayback,
    required this.rewind,
    required this.fastForward,
    required this.seek,
    this.skipChapter,
    this.enterFullscreen,
    this.exitFullscreen,
    required this.child,
  });

  @override
  State<FlowVideoGestures> createState() => _FlowVideoGesturesState();
}

enum _Zone { back, center, forward }

class _FlowVideoGesturesState extends State<FlowVideoGestures> {
  static const _sideGuard = 24.0;
  static const _dragEdgeGuard = 40.0;
  static const _dragSpanMs = 90000;
  static const _hapticIntervalMs = 5000;
  static const _seekWindow = Duration(milliseconds: 800);
  static const _touch = {PointerDeviceKind.touch};

  _Zone? _repeatZone;
  Timer? _pendingSurfaceTap;
  Timer? _repeatTimer;
  int? _baseMs;
  int _lastHapticMs = 0;
  double _targetMs = 0;
  double _startY = 0;
  bool _fineSeek = false;
  Duration? _dragTarget;
  final _fullscreenTouches = <int>{};
  bool _fullscreenMultitouch = false;

  bool get _canSwipeFullscreen =>
      widget.enterFullscreen != null || widget.exitFullscreen != null;

  _Zone _zone(Offset point) {
    final width = context.size!.width;
    if (point.dx < width / 3) return _Zone.back;
    if (point.dx > 2 * width / 3) return _Zone.forward;
    return _Zone.center;
  }

  bool _outsideBackInset(Offset point) {
    final inset = MediaQuery.systemGestureInsetsOf(context);
    final edge = math.max(_sideGuard, math.max(inset.left, inset.right));
    return point.dx >= edge && point.dx <= context.size!.width - edge;
  }

  bool _inFullscreenCenter(Offset point) {
    // The edge sliders are laid out inside the fullscreen SafeArea.
    final padding = MediaQuery.paddingOf(context);
    final width = context.size!.width - padding.horizontal;
    final x = point.dx - padding.left;
    return x >= width / 3 && x < width * 2 / 3;
  }

  void _fullscreenTouchDown(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.touch) return;
    if (_fullscreenTouches.isEmpty) _fullscreenMultitouch = false;
    _fullscreenTouches.add(event.pointer);
    if (_fullscreenTouches.length > 1) _fullscreenMultitouch = true;
  }

  void _fullscreenTouchEnded(PointerEvent event) =>
      _fullscreenTouches.remove(event.pointer);

  void _runFullscreenSwipe(VoidCallback? callback) {
    // A late second finger can arrive after the drag wins.
    if (!_fullscreenMultitouch) callback?.call();
  }

  void _clearRepeat() {
    _repeatTimer?.cancel();
    _repeatZone = null;
  }

  void _skip(_Zone zone) {
    if (!widget.canSeek) return;
    _repeatTimer?.cancel();
    _repeatZone = zone;
    _repeatTimer = Timer(_seekWindow, _clearRepeat);
    if (zone == _Zone.back) {
      widget.rewind();
    } else {
      widget.fastForward();
    }
  }

  void _tap(TapUpDetails details) {
    final zone = _zone(details.localPosition);
    if (widget.canSeek && zone == _repeatZone) {
      _cancelPendingSurfaceTap();
      _skip(zone);
      return;
    }
    if (zone != _Zone.center && !widget.canSeek) {
      _cancelPendingSurfaceTap();
      widget.toggleControls();
      return;
    }
    if (_pendingSurfaceTap != null) {
      _cancelPendingSurfaceTap();
      if (zone == _Zone.center) {
        _clearRepeat();
        widget.togglePlayback();
      } else {
        _skip(zone);
      }
      return;
    }

    // Count only taps the surface won. An ancestor DoubleTapGestureRecognizer
    // holds the arena open, also delaying taps on the child transport buttons.
    _pendingSurfaceTap = Timer(kDoubleTapTimeout, () {
      _pendingSurfaceTap = null;
      widget.toggleControls();
    });
  }

  void _cancelPendingSurfaceTap() {
    _pendingSurfaceTap?.cancel();
    _pendingSurfaceTap = null;
  }

  void _startDrag(DragStartDetails details) {
    _cancelPendingSurfaceTap();
    _clearRepeat();
    if (widget.duration <= Duration.zero) return;
    final base = widget.readPosition().inMilliseconds.clamp(
          0,
          widget.duration.inMilliseconds,
        );
    _baseMs = base;
    _lastHapticMs = base;
    _targetMs = base.toDouble();
    _startY = details.localPosition.dy;
    _fineSeek = false;
  }

  void _updateDrag(double delta, double y) {
    if (_baseMs == null) return;
    final fine = _startY - y >= FlowVideoGestures.fineSeekLift;
    if (delta == 0 && fine == _fineSeek) return;
    final width = context.size!.width;
    final duration = widget.duration.inMilliseconds;
    if (width <= 0 || duration <= 0) return;
    final span = math.min(_dragSpanMs, duration);
    // Lift a finger during an established horizontal drag for finer steps.
    // Scale only the new movement so switching precision never jumps.
    final scale = fine ? FlowVideoGestures.fineSeekScale : 1.0;
    _targetMs = (_targetMs + delta / width * span * scale)
        .clamp(0.0, duration.toDouble());
    final targetMs = _targetMs.round();
    if ((targetMs - _lastHapticMs).abs() >= _hapticIntervalMs) {
      _lastHapticMs = targetMs;
      unawaited(HapticFeedback.selectionClick());
    }
    final target = Duration(milliseconds: targetMs);
    if (target != _dragTarget || fine != _fineSeek) {
      setState(() {
        _dragTarget = target;
        _fineSeek = fine;
      });
    }
  }

  void _endDrag({required bool commit}) {
    final target = _dragTarget;
    final base = _baseMs;
    _baseMs = null;
    if (target == null) return;
    setState(() => _dragTarget = null);
    if (commit && widget.canSeek && target.inMilliseconds != base) {
      widget.seek(target);
    }
  }

  @override
  void didUpdateWidget(covariant FlowVideoGestures oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_canSwipeFullscreen) _fullscreenTouches.clear();
    if (!widget.canSeek ||
        widget.duration <= Duration.zero ||
        (oldWidget.exitFullscreen == null) != (widget.exitFullscreen == null) ||
        widget.video?.videoId != oldWidget.video?.videoId) {
      _clearRepeat();
      _dragTarget = null;
      _baseMs = null;
    } else if (_dragTarget case final target? when target > widget.duration) {
      // The decoder can replace the catalog duration during a held drag.
      _dragTarget = widget.duration;
      _targetMs = widget.duration.inMilliseconds.toDouble();
    }
  }

  @override
  void dispose() {
    _cancelPendingSurfaceTap();
    _clearRepeat();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gestureSettings = MediaQuery.maybeGestureSettingsOf(context);
    final target = _dragTarget;
    final chapter = target == null
        ? -1
        : VideoChapter.activeIndexAt(widget.chapters, target);
    final surface = RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      excludeFromSemantics: true,
      gestures: {
        if (widget.skipChapter != null)
          _ChapterTapRecognizer:
              GestureRecognizerFactoryWithHandlers<_ChapterTapRecognizer>(
            _ChapterTapRecognizer.new,
            (recognizer) => recognizer
              ..gestureSettings = gestureSettings
              ..onTwoFingersDown = () {
                _cancelPendingSurfaceTap();
                _clearRepeat();
              }
              ..onDoubleTap = (point) => widget.skipChapter?.call(
                    point.dx >= context.size!.width / 2,
                  ),
          ),
        TapGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
          () => TapGestureRecognizer(supportedDevices: _touch),
          (recognizer) => recognizer
            ..gestureSettings = gestureSettings
            ..onTapUp = _tap,
        ),
        // Separate arena entries so a held swipe cannot reverse its action
        // if rotation or another control changes fullscreen mid-gesture.
        if (widget.enterFullscreen != null)
          _FullscreenEnterDragRecognizer: GestureRecognizerFactoryWithHandlers<
              _FullscreenEnterDragRecognizer>(
            _FullscreenEnterDragRecognizer.new,
            (recognizer) => recognizer
              ..gestureSettings = gestureSettings
              ..onSwipe = () => _runFullscreenSwipe(widget.enterFullscreen),
          )
        else if (widget.exitFullscreen != null)
          _FullscreenDragRecognizer:
              GestureRecognizerFactoryWithHandlers<_FullscreenDragRecognizer>(
            _FullscreenDragRecognizer.new,
            (recognizer) => recognizer
              ..gestureSettings = gestureSettings
              ..acceptPosition = _inFullscreenCenter
              ..onSwipe = () => _runFullscreenSwipe(widget.exitFullscreen),
          ),
        if (widget.canSeek)
          _FlowSeekDragRecognizer:
              GestureRecognizerFactoryWithHandlers<_FlowSeekDragRecognizer>(
            () => _FlowSeekDragRecognizer(supportedDevices: _touch),
            (recognizer) {
              recognizer.gestureSettings = gestureSettings;
              recognizer.yieldToMultitouch = widget.skipChapter != null;
              recognizer.portrait =
                  MediaQuery.orientationOf(context) == Orientation.portrait;
              recognizer.acceptPosition = (point) =>
                  _outsideBackInset(point) &&
                  point.dy >= _dragEdgeGuard &&
                  point.dy <= context.size!.height - _dragEdgeGuard;
              recognizer.onStart = _startDrag;
              recognizer.onUpdate = (details) => _updateDrag(
                  recognizer.seekDelta(details.delta.dx),
                  details.localPosition.dy);
              recognizer.onEnd =
                  (_) => _endDrag(commit: !recognizer.endingWithCancel);
              recognizer.onCancel = () => _endDrag(commit: false);
            },
          ),
      },
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          if (target != null)
            Positioned.fill(
              child: IgnorePointer(
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      SeekPreview(
                        video: widget.video,
                        position: target,
                        duration: widget.duration,
                        chapterTitle:
                            chapter < 0 ? null : widget.chapters[chapter].title,
                      ),
                      if (_fineSeek)
                        const Padding(
                          padding: EdgeInsets.only(top: 3),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                                color: Colors.black87,
                                borderRadius:
                                    BorderRadius.all(Radius.circular(12))),
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                  horizontal: 7, vertical: 2),
                              child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.swap_horiz,
                                        size: 14, color: Colors.white),
                                    SizedBox(width: 3),
                                    Text('¼×',
                                        style: TextStyle(
                                            color: Colors.white, fontSize: 12)),
                                  ]),
                            ),
                          ),
                        ),
                    ]),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    return FullscreenVideoZoomGestures(
      zoom: FullscreenVideoZoomScope.maybeOf(context),
      child: Listener(
        onPointerDown: _canSwipeFullscreen ? _fullscreenTouchDown : null,
        onPointerUp: _canSwipeFullscreen ? _fullscreenTouchEnded : null,
        onPointerCancel: _canSwipeFullscreen ? _fullscreenTouchEnded : null,
        child: surface,
      ),
    );
  }
}

class _FullscreenDragRecognizer extends VerticalDragGestureRecognizer {
  _FullscreenDragRecognizer({this.swipeUp = false})
      : super(supportedDevices: {PointerDeviceKind.touch}) {
    onlyAcceptDragOnThreshold = swipeUp;
    dragStartBehavior = DragStartBehavior.down;
    onDown = (details) {
      _startX = details.globalPosition.dx;
      _horizontalTravel = 0;
    };
    onStart = (_) => _distance = 0;
    onUpdate = (details) => _distance += details.delta.dy;
    onEnd = (details) {
      if (!_released) return;
      if (!swipeUp) {
        if (_distance >= 56) onSwipe?.call();
        return;
      }
      final travel = -_distance;
      final fastSwipe = travel >= 32 && (details.primaryVelocity ?? 0) < -650;
      if (travel > _horizontalTravel && (travel >= 56 || fastSwipe)) {
        onSwipe?.call();
      }
    };
  }

  bool Function(Offset)? acceptPosition;
  VoidCallback? onSwipe;
  final bool swipeUp;
  double _startX = 0;
  double _horizontalTravel = 0;
  double _distance = 0;
  bool _released = false;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      (acceptPosition?.call(event.localPosition) ?? true) &&
      super.isPointerAllowed(event);

  @override
  bool hasSufficientGlobalDistanceToAccept(
          PointerDeviceKind kind, double? touchSlop) =>
      // Leave downward and horizontal drags to minimize and seek.
      (!swipeUp || -globalDistanceMoved > _horizontalTravel) &&
      super.hasSufficientGlobalDistanceToAccept(kind, touchSlop);

  @override
  void handleEvent(PointerEvent event) {
    if (swipeUp && event is PointerMoveEvent) {
      _horizontalTravel = (event.position.dx - _startX).abs();
    }
    // Flutter calls onEnd even when an accepted drag is cancelled.
    _released = event is PointerUpEvent;
    super.handleEvent(event);
  }
}

class _FullscreenEnterDragRecognizer extends _FullscreenDragRecognizer {
  _FullscreenEnterDragRecognizer() : super(swipeUp: true);
}

class _ChapterTapRecognizer extends OneSequenceGestureRecognizer {
  _ChapterTapRecognizer() : super(supportedDevices: {PointerDeviceKind.touch});

  VoidCallback? onTwoFingersDown;
  ValueChanged<Offset>? onDoubleTap;

  final _contacts = <int, ({Offset start, Offset position})>{};
  late Duration _startedAt;
  int _contactCount = 0;
  bool _candidate = false;
  Offset? _tapPoint;
  ({Duration end, Offset point})? _previousTap;

  @override
  String get debugDescription => 'two-finger double tap';

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    if (_contacts.isEmpty) {
      _startedAt = event.timeStamp;
      _contactCount = 0;
      _candidate = true;
      _tapPoint = null;
    }
    final position = event.localPosition;
    _contacts[event.pointer] = (start: position, position: position);
    _contactCount++;
    if (_contactCount == 2 && _candidate) onTwoFingersDown?.call();
    if (_contactCount > 2 || !_candidate) _rejectTap();
  }

  bool _movedBeyondSlop(PointerEvent event) {
    final contact = _contacts[event.pointer]!;
    final position = event.localPosition;
    _contacts[event.pointer] = (start: contact.start, position: position);
    final slop = computeHitSlop(event.kind, gestureSettings);
    if ((position - contact.start).distance > slop) return true;
    if (_contacts.length < 2) return false;
    final first = _contacts.values.first;
    final second = _contacts.values.last;
    final initialSpan = (first.start - second.start).distance;
    final span = (first.position - second.position).distance;
    return (span - initialSpan).abs() > slop;
  }

  void _rejectTap() {
    _previousTap = null;
    _candidate = false;
    resolve(GestureDisposition.rejected);
  }

  @override
  void rejectGesture(int pointer) {
    if (_candidate) _rejectTap();
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerDownEvent) return;
    if (_candidate &&
        (event is PointerCancelEvent ||
            event.timeStamp - _startedAt > kLongPressTimeout ||
            _movedBeyondSlop(event))) {
      _rejectTap();
    }
    if (event is! PointerUpEvent && event is! PointerCancelEvent) return;

    if (_candidate && _contacts.length == 2) {
      final first = _contacts.values.first.position;
      final second = _contacts.values.last.position;
      _tapPoint = (first + second) / 2;
      // Wait for a lift to give pinch and drag recognizers the movement.
      // Claim a still pair before the surface can turn it into a single tap.
      resolve(GestureDisposition.accepted);
    } else if (_candidate && _contactCount == 1) {
      _rejectTap();
    }
    _contacts.remove(event.pointer);
    stopTrackingIfPointerNoLongerDown(event);

    final tapPoint = _tapPoint;
    if (_candidate && _contacts.isEmpty && tapPoint != null) {
      final previous = _previousTap;
      if (previous != null &&
          _startedAt - previous.end <= kDoubleTapTimeout &&
          (tapPoint - previous.point).distance <= kDoubleTapSlop) {
        _previousTap = null;
        onDoubleTap?.call(tapPoint);
      } else {
        _previousTap = (end: event.timeStamp, point: tapPoint);
      }
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}
}

enum _HorizontalIntent { pending, accepted, rejected }

class _FlowSeekDragRecognizer extends HorizontalDragGestureRecognizer {
  _FlowSeekDragRecognizer({super.supportedDevices});

  static const _portraitIntentDistance = 32.0;
  static const _horizontalDominance = 2.0;

  bool Function(Offset)? acceptPosition;
  bool endingWithCancel = false;
  bool yieldToMultitouch = false;
  bool portrait = false;
  bool _trackingTouch = false;
  bool _requireIntent = false;
  int? _primaryPointer;
  Offset _down = Offset.zero;
  Offset _localDown = Offset.zero;
  double _directionSlop = 0;
  double _intentDistance = 0;
  double _discardFirstTravel = 0;
  _HorizontalIntent _intent = _HorizontalIntent.pending;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      (acceptPosition?.call(event.localPosition) ?? true) &&
      super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_trackingTouch) {
      if (_requireIntent) {
        // Keep a pending one-finger gesture from claiming a pinch. If seek
        // already won, a later touch does not contribute horizontal travel.
        if (_intent != _HorizontalIntent.accepted) {
          _intent = _HorizontalIntent.rejected;
          resolve(GestureDisposition.rejected);
        }
        return;
      }
      if (yieldToMultitouch) {
        // A pending one-finger seek must leave a horizontal pinch to zoom.
        resolve(GestureDisposition.rejected);
        return;
      }
    } else {
      _requireIntent = portrait;
      _primaryPointer = event.pointer;
      _down = event.position;
      _localDown = event.localPosition;
      _directionSlop = computeHitSlop(event.kind, gestureSettings);
      _intentDistance = math.max(_portraitIntentDistance, _directionSlop);
      _intent = _HorizontalIntent.pending;
      _discardFirstTravel = 0;
      // The arena can grant an automatic win when its other recognizers
      // withdraw. Do not start a portrait seek until intent is established.
      onlyAcceptDragOnThreshold = _requireIntent;
      dragStartBehavior =
          _requireIntent ? DragStartBehavior.down : DragStartBehavior.start;
    }
    _trackingTouch = true;
    super.addAllowedPointer(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
          PointerDeviceKind kind, double? touchSlop) =>
      _requireIntent
          ? _intent == _HorizontalIntent.accepted
          : super.hasSufficientGlobalDistanceToAccept(kind, touchSlop);

  void _checkIntent(PointerMoveEvent event) {
    final movement = event.position - _down;
    final horizontal = movement.dx.abs();
    final dominant = horizontal >= movement.dy.abs() * _horizontalDominance;
    if (movement.distance >= _directionSlop && !dominant) {
      // Once the motion establishes a vertical or ambiguous direction, a
      // later horizontal turn cannot start seeking during the same touch.
      _intent = _HorizontalIntent.rejected;
    } else if (dominant && horizontal >= _intentDistance) {
      _intent = _HorizontalIntent.accepted;
      final localHorizontal = (event.localPosition.dx - _localDown.dx).abs();
      _discardFirstTravel = _intentDistance * localHorizontal / horizontal;
    }
  }

  double seekDelta(double delta) {
    final discarded = _discardFirstTravel;
    _discardFirstTravel = 0;
    if (discarded == 0) return delta;
    // DragStartBehavior.down includes accumulated movement in the first
    // update, even for one large initial move. Count only surplus travel.
    return math.max(0.0, delta.abs() - discarded) * delta.sign;
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _trackingTouch = false;
    super.didStopTrackingLastPointer(pointer);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (_requireIntent &&
        _intent == _HorizontalIntent.pending &&
        event.pointer == _primaryPointer &&
        event is PointerMoveEvent) {
      _checkIntent(event);
    }
    // Once the drag has won, Flutter reports both up and cancel as onEnd.
    endingWithCancel = event is PointerCancelEvent;
    super.handleEvent(event);
  }
}
