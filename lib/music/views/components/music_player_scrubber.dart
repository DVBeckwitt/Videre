import 'dart:async';
import 'dart:math' as math;

import 'package:clipious/music/models/music_player_appearance.dart';
import 'package:clipious/utils/media_duration.dart';
import 'package:clipious/utils/motion.dart';
import 'package:clipious/utils/views/components/seek_slider_track.dart';
import 'package:flutter/gestures.dart' show computeHitSlop;
import 'package:flutter/material.dart';

/// The position slider changes its track and thumb with the player's style.
/// Flutter owns pointer gestures, focus, keyboard input, and slider semantics.
class MusicPlayerScrubber extends StatefulWidget {
  const MusicPlayerScrubber({
    super.key,
    required this.style,
    required this.semanticLabel,
    required this.maxPosition,
    required this.position,
    this.onChanged,
    required this.onChangeEnd,
    this.waveformPeaks,
    this.lyricAt,
    this.prepareLyrics,
    this.isCurrent,
    this.footer,
  });

  final MusicScrubberStyle style;
  final String semanticLabel;
  final double maxPosition;
  final double position;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;
  final String? Function(Duration position)? lyricAt;
  final Future<void> Function()? prepareLyrics;
  final bool Function()? isCurrent;
  final Widget Function(double position)? footer;

  /// Absolute amplitude peaks from 0 to 1 in playback order.
  final List<double>? waveformPeaks;

  @override
  State<MusicPlayerScrubber> createState() => _MusicPlayerScrubberState();
}

class _MusicPlayerScrubberState extends State<MusicPlayerScrubber> {
  final _overlay = OverlayPortalController();
  double? _preview;
  double? _keyHint;
  Timer? _hintTimer;
  final _pointers = <int>{};
  Offset? _pointerOrigin;
  bool _ignoreDrag = false;
  Rect? _dragTrack;
  double? _dragTarget;
  int _gesture = 0;

  bool get _current => mounted && widget.isCurrent?.call() != false;

  Future<void> _prepare(int gesture, Future<void> Function() prepare) async {
    await prepare();
    if (_current && gesture == _gesture && _overlay.isShowing) setState(() {});
  }

  void _update(double value) {
    final starting = _preview == null && _keyHint == null;
    _hintTimer?.cancel();
    _keyHint = null;
    setState(() => _preview = value);
    if (starting && widget.lyricAt != null) {
      _overlay.show();
      final prepare = widget.prepareLyrics;
      if (prepare != null) unawaited(_prepare(_gesture, prepare));
    }
  }

  void _cancel() {
    if (!mounted) return;
    _hintTimer?.cancel();
    _keyHint = null;
    _dragTrack = null;
    _dragTarget = null;
    _gesture++;
    if (_overlay.isShowing) _overlay.hide();
    setState(() => _preview = null);
  }

  void _finish(double value) {
    if (_preview == null) return;
    // Slider also ends a held tap when a parent scroll takes the gesture.
    if (!_current || _pointers.isNotEmpty) return _cancel();
    value = _dragTarget ?? value;
    if (_dragTrack == null && widget.lyricAt != null) {
      // A keyboard or accessibility step starts and finishes in one frame.
      // Keep its hint readable while the slider resumes following playback.
      _keyHint = value;
      setState(() => _preview = null);
      _hintTimer = Timer(const Duration(milliseconds: 1200), _cancel);
    } else {
      _cancel();
    }
    widget.onChangeEnd?.call(value);
  }

  @override
  void dispose() {
    _hintTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final foreground = Theme.of(context).colorScheme.onSurface;
    final theme = SliderTheme.of(context).copyWith(
      activeTrackColor: foreground,
      inactiveTrackColor: foreground.withValues(alpha: 0.16),
      thumbColor: foreground,
    );
    const SliderTrackShape regularTrack = RoundedRectSliderTrackShape();
    final peaks = widget.waveformPeaks;
    final hasWaveform = peaks != null && peaks.isNotEmpty;
    final scrubberTheme = switch (widget.style) {
      MusicScrubberStyle.gapped => theme.copyWith(
          trackHeight: 12,
          trackShape: const GappedSliderTrackShape(),
          thumbShape: const HandleThumbShape(),
          thumbSize: const WidgetStatePropertyAll(Size(4, 32)),
          trackGap: 6,
        ),
      MusicScrubberStyle.continuous => theme.copyWith(
          trackHeight: 5,
          trackShape: regularTrack,
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
        ),
      MusicScrubberStyle.wave => theme.copyWith(
          trackHeight: 4,
          trackShape: hasWaveform ? _WaveformTrackShape(peaks) : regularTrack,
          inactiveTrackColor:
              hasWaveform ? foreground.withValues(alpha: 0.45) : null,
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
        ),
    };

    final rtl = Directionality.of(context) == TextDirection.rtl;
    final gestures = MediaQuery.gestureSettingsOf(context);
    void start(double value) {
      if (!_current || _ignoreDrag) return;
      if (_pointers.isNotEmpty) {
        _dragTrack = seekSliderTrack(context, scrubberTheme);
      }
      _update(value);
    }

    void change(double value) {
      if (_preview == value || !_current || _ignoreDrag) return;
      if (_preview == null && _pointers.isNotEmpty) return;
      _update(value);
      widget.onChanged?.call(value);
    }

    // An initial hold opens the preview before Flutter's horizontal drag
    // recognizer starts counting deltas. Keep the target under the finger.
    void follow(PointerEvent event) {
      if (!_pointers.contains(event.pointer) || _pointers.length != 1) return;
      if (_pointerOrigin case final origin?) {
        final delta = event.position - origin;
        if (math.max(delta.dx.abs(), delta.dy.abs()) >
            computeHitSlop(event.kind, gestures)) {
          _pointerOrigin = null;
          if (delta.dy.abs() > delta.dx.abs()) {
            _ignoreDrag = true;
            return _cancel();
          }
        }
      }
      if (_preview == null) return;
      final track = _dragTrack;
      if (track == null || track.width <= 0) return;
      final t =
          ((event.localPosition.dx - track.left) / track.width).clamp(0.0, 1.0);
      _dragTarget = (rtl ? 1 - t : t) * widget.maxPosition;
      change(_dragTarget!);
    }

    void release(PointerEvent event) {
      if (!_pointers.remove(event.pointer)) return;
      if (event is PointerCancelEvent) _cancel();
      if (_pointers.isEmpty && _ignoreDrag) {
        // Slider can resolve a pending tap later in this same pointer dispatch.
        scheduleMicrotask(() {
          if (_pointers.isEmpty) _ignoreDrag = false;
        });
      }
    }

    final position =
        (_preview ?? widget.position).clamp(0.0, widget.maxPosition);
    final enabled = widget.onChangeEnd != null || widget.onChanged != null;
    final slider = MergeSemantics(
      child: Semantics(
        label: widget.semanticLabel,
        child: SliderTheme(
          data: scrubberTheme,
          child: Slider(
            key: const ValueKey('music-player-progress'),
            max: widget.maxPosition,
            value: position,
            semanticFormatterCallback: (value) {
              final time = Duration(milliseconds: value.round());
              final cue = _preview == value || _keyHint == value
                  ? widget.lyricAt?.call(time)
                  : null;
              return cue == null || cue.isEmpty
                  ? prettyDurationCustom(time)
                  : '${prettyDurationCustom(time)} · $cue';
            },
            onChangeStart: enabled ? start : null,
            onChanged:
                !enabled ? null : (value) => change(_dragTarget ?? value),
            onChangeEnd: enabled ? _finish : null,
          ),
        ),
      ),
    );
    final track = OverlayPortal.overlayChildLayoutBuilder(
      controller: _overlay,
      overlayChildBuilder: (context, info) {
        final value = _preview ?? _keyHint;
        if (value == null || !_current) return const SizedBox.shrink();
        final time = Duration(milliseconds: value.round());
        final bounds = MatrixUtils.transformRect(
            info.childPaintTransform, Offset.zero & info.childSize);
        final fraction = (value / widget.maxPosition).clamp(0.0, 1.0);
        final track =
            _dragTrack ?? seekSliderTrack(this.context, scrubberTheme);
        final x = track.left + track.width * (rtl ? 1 - fraction : fraction);
        final target = MatrixUtils.transformPoint(
            info.childPaintTransform, Offset(x, info.childSize.height / 2));
        return IgnorePointer(
            child: ExcludeSemantics(
                child: CustomSingleChildLayout(
          delegate: _ScrubPreviewPosition(target, bounds.height / 2),
          child: _ScrubPreview(time: time, lyric: widget.lyricAt?.call(time)),
        )));
      },
      child: Listener(
          onPointerDown: (event) {
            _pointers.add(event.pointer);
            _ignoreDrag = _pointers.length != 1;
            _pointerOrigin = _ignoreDrag ? null : event.position;
            if (_ignoreDrag) _cancel();
          },
          onPointerMove: follow,
          onPointerUp: (event) {
            follow(event);
            release(event);
          },
          onPointerCancel: release,
          child: slider),
    );
    final footer = widget.footer;
    return footer == null ? track : Column(children: [track, footer(position)]);
  }
}

class _ScrubPreviewPosition extends SingleChildLayoutDelegate {
  const _ScrubPreviewPosition(this.target, this.clearance);
  final Offset target;
  final double clearance;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints parent) =>
      BoxConstraints(
          maxWidth: math.min(300, math.max(0, parent.maxWidth - 24)));

  @override
  Offset getPositionForChild(Size size, Size childSize) => positionDependentBox(
      size: size,
      childSize: childSize,
      target: target,
      preferBelow: false,
      verticalOffset: clearance + 2);

  @override
  bool shouldRelayout(_ScrubPreviewPosition oldDelegate) =>
      target != oldDelegate.target || clearance != oldDelegate.clearance;
}

class _ScrubPreview extends StatelessWidget {
  const _ScrubPreview({required this.time, required this.lyric});
  final Duration time;
  final String? lyric;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = lyric;
    final label =
        '${prettyDurationCustom(time)}.${time.inMilliseconds.remainder(1000) ~/ 100}';
    return TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration:
            AppMotion.fadeDuration(context, const Duration(milliseconds: 100)),
        builder: (context, opacity, child) =>
            Opacity(opacity: opacity, child: child),
        child: Material(
          key: const ValueKey('music-player-scrub-preview'),
          color: colors.inverseSurface,
          elevation: 4,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(label,
                    key: const ValueKey('music-player-scrub-time'),
                    style: theme.textTheme.labelLarge?.copyWith(
                        color: colors.onInverseSurface,
                        fontFeatures: const [FontFeature.tabularFigures()])),
                if (text != null && text.isNotEmpty)
                  Text(text,
                      key: const ValueKey('music-player-scrub-lyric'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: colors.onInverseSurface)),
              ])),
        ));
  }
}

class _WaveformTrackShape extends SliderTrackShape with BaseSliderTrackShape {
  const _WaveformTrackShape(this.peaks);

  final List<double> peaks;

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
    if (track.isEmpty) return;

    final barCount = math.min(peaks.length, math.max(1, track.width ~/ 3));
    final spacing = track.width / barCount;
    final barWidth = math.min(2.0, spacing * 0.65);
    final maxHalfHeight = math.min(
      12.0,
      (parentBox.size.height - barWidth) / 2,
    );
    if (maxHalfHeight <= 0) return;
    final minHalfHeight = math.min(1.0, maxHalfHeight);
    final active = Paint()
      ..color = Color.lerp(
        sliderTheme.disabledActiveTrackColor,
        sliderTheme.activeTrackColor,
        enableAnimation.value,
      )!
      ..strokeCap = StrokeCap.round
      ..strokeWidth = barWidth;
    final inactive = Paint()
      ..color = Color.lerp(
        sliderTheme.disabledInactiveTrackColor,
        sliderTheme.inactiveTrackColor,
        enableAnimation.value,
      )!
      ..strokeCap = StrokeCap.round
      ..strokeWidth = barWidth;

    final rtl = textDirection == TextDirection.rtl;
    final centerY = track.center.dy;
    for (var bar = 0; bar < barCount; bar++) {
      // Retain short transients when several peaks share a bar at this width.
      final begin = bar * peaks.length ~/ barCount;
      final end = (bar + 1) * peaks.length ~/ barCount;
      var peak = 0.0;
      for (var sample = begin; sample < end; sample++) {
        peak = math.max(peak, peaks[sample]);
      }
      final distance = (bar + 0.5) * spacing;
      final x = rtl ? track.right - distance : track.left + distance;
      final played = rtl ? x >= thumbCenter.dx : x <= thumbCenter.dx;
      final halfHeight = minHalfHeight + (maxHalfHeight - minHalfHeight) * peak;
      context.canvas.drawLine(
        Offset(x, centerY - halfHeight),
        Offset(x, centerY + halfHeight),
        played ? active : inactive,
      );
    }
  }
}
