import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../utils.dart';
import '../../../utils/models/pair.dart';
import '../../../videos/models/video_chapter.dart';
import 'flow_video_gestures.dart';
import 'minimize_on_swipe_down.dart';
import 'watch_chapter_markers.dart';

/// Flutter translation of Flow's PlayerBottomBar, PlayerTimePill and
/// edge-aligned PlayerSeekbarRow from revision 565d1f7a.
class FlowWatchTransport extends StatefulWidget {
  final Duration position;
  final Duration duration;
  final Duration buffer;
  final List<Pair<int>> sponsorIntervals;
  final List<VideoChapter> chapters;
  final Widget? chapterAction;
  final bool showActions;
  final bool showTime;
  final bool scrubbing;
  final bool isLive;
  final bool muted;
  final VoidCallback onToggleMute;
  final VoidCallback onFullscreen;
  final VoidCallback onInteract;
  final ValueChanged<double> onScrubStart;
  final VoidCallback onScrubCancel;
  final ValueChanged<double> onScrub;
  final ValueChanged<double> onScrubFinished;

  const FlowWatchTransport({
    super.key,
    required this.position,
    required this.duration,
    required this.buffer,
    required this.sponsorIntervals,
    this.chapters = const [],
    this.chapterAction,
    required this.showActions,
    required this.showTime,
    this.scrubbing = false,
    required this.isLive,
    required this.muted,
    required this.onToggleMute,
    required this.onFullscreen,
    required this.onInteract,
    required this.onScrubStart,
    required this.onScrubCancel,
    required this.onScrub,
    required this.onScrubFinished,
  });

  @override
  State<FlowWatchTransport> createState() => _FlowWatchTransportState();
}

class _FlowWatchTransportState extends State<FlowWatchTransport> {
  bool _remaining = false;

  @override
  Widget build(BuildContext context) {
    final duration = widget.duration.inMilliseconds.toDouble();
    final visible = widget.showActions || widget.showTime || widget.scrubbing;
    final portrait = MediaQuery.orientationOf(context) == Orientation.portrait;
    final hasTimePill = widget.isLive || duration > 0;
    final format = Theme.of(context).textTheme.labelMedium;
    final locals = AppLocalizations.of(context)!;
    final current = prettyDurationCustom(widget.position);
    final remaining = widget.duration - widget.position;
    final elapsed = _remaining
        ? '-${prettyDurationCustom(remaining.isNegative ? Duration.zero : remaining)}'
        : current;
    final total = prettyDurationCustom(widget.duration);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (visible && !widget.scrubbing)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
                mainAxisAlignment: portrait
                    ? MainAxisAlignment.spaceBetween
                    : MainAxisAlignment.start,
                children: [
                  if (hasTimePill)
                    Flexible(
                      child: Material(
                        color: Colors.black54,
                        shape: const StadiumBorder(),
                        child: InkWell(
                          key: const ValueKey('flow-watch-time-pill'),
                          customBorder: const StadiumBorder(),
                          onTap: widget.isLive
                              ? null
                              : () {
                                  setState(() => _remaining = !_remaining);
                                  widget.onInteract();
                                },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 7),
                            child: Text(
                              widget.isLive
                                  ? '$current · ${locals.streamIsLive}'
                                  : '$elapsed / $total',
                              style: format?.copyWith(color: Colors.white),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (widget.showActions) ...[
                    if (widget.chapterAction case final action?)
                      Expanded(child: action)
                    else if (!portrait || !hasTimePill)
                      const Spacer(),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: widget.onToggleMute,
                        icon: Icon(widget.muted
                            ? Icons.volume_off_rounded
                            : Icons.volume_up_rounded),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: widget.onFullscreen,
                        icon: const Icon(Icons.fullscreen_rounded),
                      ),
                    ]),
                  ],
                ]),
          ),
        if (widget.isLive)
          const ColoredBox(color: Colors.redAccent, child: SizedBox(height: 3))
        else if (duration > 0)
          SizedBox(
            height: 34,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: visible ? 5 : 3,
                padding: EdgeInsets.zero,
                overlayShape: SliderComponentShape.noOverlay,
                thumbShape: visible
                    ? const RoundSliderThumbShape(enabledThumbRadius: 5)
                    : SliderComponentShape.noThumb,
                thumbColor: Colors.white,
                trackShape: _FlowSeekTrack(
                    widget.duration, widget.sponsorIntervals, widget.chapters),
              ),
              // Media time increases left to right independently from text.
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: WatchTimeline(
                  onCancel: widget.onScrubCancel,
                  slider: Slider(
                    key: const ValueKey('flow-watch-seekbar'),
                    value: widget.position.inMilliseconds
                        .clamp(0, duration)
                        .toDouble(),
                    secondaryTrackValue: widget.buffer.inMilliseconds
                        .clamp(0, duration)
                        .toDouble(),
                    max: duration,
                    onChangeStart: widget.onScrubStart,
                    onChanged: widget.onScrub,
                    onChangeEnd: widget.onScrubFinished,
                    semanticFormatterCallback: (milliseconds) => watchSeekLabel(
                        Duration(milliseconds: milliseconds.round()),
                        widget.chapters),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class WatchTimeline extends StatefulWidget {
  const WatchTimeline(
      {super.key, required this.slider, required this.onCancel});

  final Slider slider;
  final VoidCallback onCancel;

  @override
  State<WatchTimeline> createState() => _WatchTimelineState();
}

class _WatchTimelineState extends State<WatchTimeline> {
  double _startY = 0;
  double _target = 0;
  double _trackWidth = 0;
  bool _fine = false;

  double get _preview => _target.clamp(0.0, widget.slider.max);

  @override
  void didUpdateWidget(WatchTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.slider.max <= 0) _fine = false;
  }

  Rect _track() {
    final theme = SliderTheme.of(context);
    final shape = theme.trackShape ?? const RoundedRectSliderTrackShape();
    return shape.getPreferredRect(
      parentBox: context.findRenderObject()! as RenderBox,
      isEnabled: true,
      sliderTheme: theme.copyWith(
        trackHeight: theme.trackHeight ?? 4,
        thumbShape: theme.thumbShape ?? const RoundSliderThumbShape(),
        overlayShape: theme.overlayShape ?? const RoundSliderOverlayShape(),
      ),
    );
  }

  void _handle(PointerEvent event) {
    final slider = widget.slider;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    if (event is PointerDownEvent) {
      MinimizeOnSwipeDown.excludePointer(context, event.pointer);
      final track = _track();
      _trackWidth = track.width;
      if (_trackWidth <= 0) return;
      _startY = event.position.dy;
      final fraction = (event.localPosition.dx - track.left) / _trackWidth;
      _target = (rtl ? 1 - fraction : fraction) * slider.max;
      slider.onChangeStart!(_preview);
    } else if (event is PointerMoveEvent && _trackWidth > 0) {
      final fine =
          _startY - event.position.dy >= FlowVideoGestures.fineSeekLift;
      if (fine != _fine) setState(() => _fine = fine);
      final scale = fine ? FlowVideoGestures.fineSeekScale : 1.0;
      final delta = event.localDelta.dx / _trackWidth * slider.max * scale;
      _target += rtl ? -delta : delta;
      slider.onChanged!(_preview);
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      if (_fine) setState(() => _fine = false);
      if (event is PointerCancelEvent) {
        widget.onCancel();
      } else if (_trackWidth > 0) {
        slider.onChangeEnd!(_preview);
      }
    }
  }

  @override
  Widget build(BuildContext context) => RawGestureDetector(
        excludeFromSemantics: true,
        gestures: {
          if (widget.slider.max > 0)
            _TimelineTouch:
                GestureRecognizerFactoryWithHandlers<_TimelineTouch>(
              _TimelineTouch.new,
              (recognizer) => recognizer.onPointer = _handle,
            ),
        },
        child: Listener(
            onPointerCancel: (event) {
              if (event.kind != PointerDeviceKind.touch) widget.onCancel();
            },
            child: Stack(fit: StackFit.passthrough, children: [
              widget.slider,
              if (_fine)
                const Positioned(
                    right: 8,
                    top: 0,
                    child: ColoredBox(
                        color: Colors.black87,
                        child: Text('¼×',
                            style:
                                TextStyle(color: Colors.white, fontSize: 12)))),
            ])),
      );
}

// Slider ends an active tap when a vertical swipe wins. Keep only touches
// that began on the timeline so the fullscreen swipe cannot end a scrub.
class _TimelineTouch extends PrimaryPointerGestureRecognizer {
  _TimelineTouch()
      : super(
            supportedDevices: const {PointerDeviceKind.touch},
            postAcceptSlopTolerance: null);

  late ValueChanged<PointerEvent> onPointer;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }

  @override
  void handlePrimaryPointer(PointerEvent event) => onPointer(event);

  @override
  String get debugDescription => 'timeline touch';
}

/// The illustrated band hugs the edge while the larger Slider target remains
/// accessible. Flow overlays mark admitted sponsor ranges above played bytes.
class _FlowSeekTrack extends RectangularSliderTrackShape {
  final Duration duration;
  final List<Pair<int>> sponsorIntervals;
  final List<VideoChapter> chapters;

  const _FlowSeekTrack(this.duration, this.sponsorIntervals, this.chapters);

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final height = sliderTheme.trackHeight ?? 3;
    final thumbRadius =
        sliderTheme.thumbShape!.getPreferredSize(isEnabled, isDiscrete).width /
            2;
    return Rect.fromLTWH(
      offset.dx + thumbRadius,
      offset.dy + parentBox.size.height - height - thumbRadius,
      (parentBox.size.width - 2 * thumbRadius)
          .clamp(0.0, parentBox.size.width)
          .toDouble(),
      height,
    );
  }

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
  }) {
    final track = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final canvas = context.canvas;
    final brush = Paint();
    void band(double from, double to, Color color) {
      if (to <= from) return;
      canvas.drawRect(Rect.fromLTRB(from, track.top, to, track.bottom),
          brush..color = color);
    }

    double at(int ms) =>
        track.left + track.width * (ms / duration.inMilliseconds).clamp(0, 1);
    band(track.left, track.right, Colors.white24);
    if (secondaryOffset != null) {
      band(track.left, secondaryOffset.dx, Colors.white54);
    }
    band(track.left, thumbCenter.dx, Colors.white);
    for (final interval in sponsorIntervals) {
      band(at(interval.first), at(interval.last), const Color(0xff42bba9));
    }
    paintWatchChapterMarkers(canvas, track,
        chapters: chapters, duration: duration, textDirection: textDirection);
  }
}
