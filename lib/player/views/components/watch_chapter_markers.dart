import 'dart:math' as math;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/material.dart';

import '../../../utils/media_duration.dart';
import '../../../utils/timeline.dart';
import '../../../videos/models/video_chapter.dart';

String watchSeekLabel(Duration position, List<VideoChapter> chapters) {
  final time = prettyDurationCustom(position);
  final index = VideoChapter.activeIndexAt(chapters, position);
  return index < 0 ? time : '$time · ${chapters[index].title}';
}

/// Draw chapter boundaries on an existing track, after its progress and
/// sponsor bands. The slider still paints its thumb on top.
void paintWatchChapterMarkers(
  Canvas canvas,
  Rect track, {
  required List<VideoChapter> chapters,
  required Duration duration,
  required TextDirection textDirection,
}) {
  final total = duration.inMicroseconds;
  if (chapters.isEmpty || total <= 0 || track.isEmpty) return;
  const minimumGap = 10.0 - precisionErrorTolerance;
  final spacing = math.max(1, (total * minimumGap / track.width).ceil());
  final edge = (spacing / 2).ceil();

  int firstAtOrAfter(int time) =>
      activeTimelineIndex(chapters, time - 1, (c) => c.start.inMicroseconds) +
      1;
  var index = firstAtOrAfter(edge);
  if (index >= chapters.length) return;
  final dark = Paint()..color = Colors.black;
  final light = Paint()..color = Colors.white;
  while (index < chapters.length) {
    final start = chapters[index].start.inMicroseconds;
    if (start >= total - edge) break;
    final distance = track.width * (start / total);
    final x = textDirection == TextDirection.ltr
        ? track.left + distance
        : track.right - distance;
    canvas.drawRect(
        Rect.fromLTRB(x - 1.5, track.top, x + 1.5, track.bottom), dark);
    canvas.drawRect(
        Rect.fromLTRB(x - .5, track.top, x + .5, track.bottom), light);
    if (total - start <= spacing) break;
    index++;
    // Skip a dense cluster in one lookup; paint work follows visible width.
    if (index < chapters.length &&
        chapters[index].start.inMicroseconds < start + spacing) {
      index = firstAtOrAfter(start + spacing);
    }
  }
}

/// A non-interactive overlay for the TV progress band.
class WatchChapterMarkers extends StatelessWidget {
  const WatchChapterMarkers({
    super.key,
    required this.chapters,
    required this.duration,
    required this.textDirection,
  });

  final List<VideoChapter> chapters;
  final Duration duration;
  final TextDirection textDirection;

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: ExcludeSemantics(
          child: CustomPaint(
            painter: _MarkerPainter(chapters, duration, textDirection),
          ),
        ),
      );
}

class _MarkerPainter extends CustomPainter {
  const _MarkerPainter(this.chapters, this.duration, this.textDirection);
  final List<VideoChapter> chapters;
  final Duration duration;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) => paintWatchChapterMarkers(
        canvas,
        Offset.zero & size,
        chapters: chapters,
        duration: duration,
        textDirection: textDirection,
      );

  @override
  bool shouldRepaint(_MarkerPainter old) =>
      chapters != old.chapters ||
      duration != old.duration ||
      textDirection != old.textDirection;
}

/// The Material track used by fullscreen and downloaded Watch playback.
class WatchChapterSliderTrack extends RoundedRectSliderTrackShape {
  const WatchChapterSliderTrack(this.chapters, this.duration);
  final List<VideoChapter> chapters;
  final Duration duration;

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
    double additionalActiveTrackHeight = 2,
  }) {
    super.paint(context, offset,
        parentBox: parentBox,
        sliderTheme: sliderTheme,
        enableAnimation: enableAnimation,
        textDirection: textDirection,
        thumbCenter: thumbCenter,
        secondaryOffset: secondaryOffset,
        isDiscrete: isDiscrete,
        isEnabled: isEnabled,
        additionalActiveTrackHeight: additionalActiveTrackHeight);
    final track = getPreferredRect(
        parentBox: parentBox,
        offset: offset,
        sliderTheme: sliderTheme,
        isEnabled: isEnabled,
        isDiscrete: isDiscrete);
    paintWatchChapterMarkers(context.canvas, track,
        chapters: chapters, duration: duration, textDirection: textDirection);
  }
}
