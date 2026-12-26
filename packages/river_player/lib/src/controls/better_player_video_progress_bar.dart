import 'dart:async';

import 'package:flutter/material.dart';
import 'package:river_player/src/controls/better_player_progress_colors.dart';
import 'package:river_player/src/core/better_player_controller.dart';
import 'package:river_player/src/video_player/video_player.dart';

/// The two themes share the same seek and playback lifecycle.
class BetterPlayerVideoProgressBar extends StatefulWidget {
  BetterPlayerVideoProgressBar(
    this.controller,
    this.betterPlayerController, {
    required this.cupertino,
    BetterPlayerProgressColors? colors,
    this.onDragEnd,
    this.onDragStart,
    this.onDragUpdate,
    this.onTapDown,
    super.key,
  }) : colors = colors ?? BetterPlayerProgressColors();

  final VideoPlayerController? controller;
  final BetterPlayerController? betterPlayerController;
  final BetterPlayerProgressColors colors;
  final bool cupertino;
  final VoidCallback? onDragStart;
  final VoidCallback? onDragEnd;
  final VoidCallback? onDragUpdate;
  final VoidCallback? onTapDown;

  @override
  State<BetterPlayerVideoProgressBar> createState() => _ProgressBarState();
}

class _ProgressBarState extends State<BetterPlayerVideoProgressBar> {
  bool _resume = false;
  bool _dragging = false;
  Duration? _preview;
  Timer? _clearPreview;

  @override
  void didUpdateWidget(BetterPlayerVideoProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller ||
        widget.betterPlayerController != oldWidget.betterPlayerController) {
      _clearPreview?.cancel();
      _preview = null;
      _dragging = _resume = false;
    }
  }

  @override
  void dispose() {
    _clearPreview?.cancel();
    super.dispose();
  }

  void _seek(Offset global) {
    final box = context.findRenderObject() as RenderBox;
    final duration = widget.controller?.value.duration;
    if (duration == null || duration <= Duration.zero || box.size.width <= 0) {
      return;
    }
    final fraction = box.globalToLocal(global).dx / box.size.width;
    final position = duration * fraction.clamp(0.0, 1.0);
    setState(() => _preview = position);
    unawaited(widget.betterPlayerController!.seekTo(position));
  }

  void _expirePreview() {
    _clearPreview?.cancel();
    _clearPreview = Timer(const Duration(seconds: 1), () {
      setState(() => _preview = null);
    });
  }

  void _endDrag() {
    if (!_dragging) return;
    _dragging = false;
    // The decoder honors the latest play/pause request even if a seek is
    // still in flight. An older seek must never restart a later pause.
    if (_resume) unawaited(widget.betterPlayerController!.play());
    _expirePreview();
    widget.onDragEnd?.call();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    if (controller == null) return const SizedBox.shrink();
    final player = widget.betterPlayerController;
    final enabled =
        player?.betterPlayerControlsConfiguration.enableProgressBarDrag ??
            false;
    final size = MediaQuery.sizeOf(context);
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: controller,
      builder: (_, value, __) {
        final canSeek =
            enabled && (value.duration ?? Duration.zero) > Duration.zero;
        return GestureDetector(
          onHorizontalDragStart: !canSeek
              ? null
              : (_) {
                  _clearPreview?.cancel();
                  _dragging = true;
                  _resume = controller.value.isPlaying;
                  if (_resume) unawaited(controller.pause());
                  widget.onDragStart?.call();
                },
          onHorizontalDragUpdate: !canSeek
              ? null
              : (details) {
                  _seek(details.globalPosition);
                  widget.onDragUpdate?.call();
                },
          onHorizontalDragEnd: !canSeek ? null : (_) => _endDrag(),
          onHorizontalDragCancel: !canSeek ? null : _endDrag,
          onTapDown: !canSeek
              ? null
              : (details) {
                  _seek(details.globalPosition);
                  _expirePreview();
                  widget.onTapDown?.call();
                },
          child: Center(
            child: Container(
              width: size.width,
              height: widget.cupertino ? size.height : size.height / 2,
              color: Colors.transparent,
              child: CustomPaint(
                painter: _ProgressBarPainter(value, _preview ?? value.position,
                    widget.colors, widget.cupertino),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ProgressBarPainter extends CustomPainter {
  const _ProgressBarPainter(
      this.value, this.position, this.colors, this.cupertino);

  final VideoPlayerValue value;
  final Duration position;
  final BetterPlayerProgressColors colors;
  final bool cupertino;

  @override
  bool shouldRepaint(_ProgressBarPainter old) =>
      old.position != position ||
      old.value.duration != value.duration ||
      old.value.buffered != value.buffered ||
      old.colors != colors ||
      old.cupertino != cupertino;

  @override
  void paint(Canvas canvas, Size size) {
    final height = cupertino ? 5.0 : 2.0;
    final top = size.height / 2 - (cupertino ? height / 2 : 0);
    void bar(double start, double end, Paint paint) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTRB(start, top, end, top + height),
            const Radius.circular(4)),
        paint,
      );
    }

    bar(0, size.width, colors.backgroundPaint);
    final duration = value.duration;
    if (duration == null || duration <= Duration.zero) return;
    double x(Duration time) =>
        (time.inMicroseconds / duration.inMicroseconds).clamp(0.0, 1.0) *
        size.width;
    for (final range in value.buffered) {
      bar(x(range.start), x(range.end), colors.bufferedPaint);
    }
    final played = x(position);
    bar(0, played, colors.playedPaint);
    final center = Offset(played, top + height / 2);
    if (cupertino) {
      final shadow = Path()
        ..addOval(Rect.fromCircle(center: center, radius: 6));
      canvas.drawShadow(shadow, Colors.black, 0.2, false);
    }
    canvas.drawCircle(center, 6, colors.handlePaint);
  }
}
