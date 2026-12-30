import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

class MusicListScrollPhysics extends ScrollPhysics {
  const MusicListScrollPhysics({super.parent});

  @override
  MusicListScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      MusicListScrollPhysics(parent: buildParent(ancestor));

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    // Keep the last row visible when the mini player reclaims its space.
    final lost = oldPosition.viewportDimension - newPosition.viewportDimension;
    if (!isScrolling &&
        lost > 0 &&
        oldPosition.pixels > oldPosition.minScrollExtent &&
        oldPosition.pixels == oldPosition.maxScrollExtent &&
        (newPosition.extentAfter - lost).abs() < precisionErrorTolerance) {
      return newPosition.maxScrollExtent;
    }
    return super.adjustPositionForNewDimensions(
        oldPosition: oldPosition,
        newPosition: newPosition,
        isScrolling: isScrolling,
        velocity: velocity);
  }
}
