import 'package:flutter/material.dart';

Rect seekSliderTrack(BuildContext context, SliderThemeData theme) {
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
