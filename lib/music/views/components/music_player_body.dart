import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../models/music_player_appearance.dart';

typedef _Dimensions = ({
  double height,
  MusicNowPlayingStyle style,
  bool center,
  bool preview,
});

class MusicPlayerBody extends MultiChildRenderObjectWidget {
  MusicPlayerBody({
    super.key,
    required double height,
    required MusicNowPlayingStyle style,
    required bool center,
    required bool preview,
    required Widget Function(double edge) artwork,
    required Widget controls,
  })  : _dimensions =
            (height: height, style: style, center: center, preview: preview),
        super(children: [
          LayoutBuilder(builder: (_, slot) => artwork(slot.maxHeight)),
          controls,
        ]);

  final _Dimensions _dimensions;

  @override
  RenderBox createRenderObject(BuildContext context) =>
      RenderMusicPlayerBody._(_dimensions);

  @override
  void updateRenderObject(
      BuildContext context, covariant RenderMusicPlayerBody renderObject) {
    renderObject._updateDimensions(_dimensions);
  }
}

class _BodyParentData extends ContainerBoxParentData<RenderBox> {}

class RenderMusicPlayerBody extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _BodyParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _BodyParentData> {
  RenderMusicPlayerBody._(this._dimensions);

  _Dimensions _dimensions;
  double? _mountedControlsHeight;

  void _updateDimensions(_Dimensions value) {
    if (_dimensions == value) return;
    _dimensions = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    child.parentData = _BodyParentData();
  }

  @override
  void performLayout() {
    const spacing = 12.0;
    final (:height, :style, :center, :preview) = _dimensions;
    final cover = firstChild!;
    final controls = lastChild!;
    final width = constraints.maxWidth;
    controls.layout(BoxConstraints.tightFor(width: width),
        parentUsesSize: true);

    // Keep the mounted artwork still while a pending song previews its title.
    if (!preview) _mountedControlsHeight = controls.size.height;
    final available = height - (_mountedControlsHeight ?? controls.size.height);
    final compact = style == MusicNowPlayingStyle.compact;
    final limit = style == MusicNowPlayingStyle.largeArtwork ? 510.0 : 480.0;
    final edge = math.min(width, (available - spacing).clamp(116.0, limit)) *
        (compact ? 0.68 : 1.0);
    cover.layout(BoxConstraints.tight(Size(width, edge)));
    final slack =
        center && !compact ? math.max(0.0, available - edge - spacing) : 0.0;
    final controlsTop = edge + spacing + slack;
    (cover.parentData! as BoxParentData).offset =
        Offset(0, (spacing + slack) / 2);
    (controls.parentData! as BoxParentData).offset = Offset(0, controlsTop);
    size =
        constraints.constrain(Size(width, controlsTop + controls.size.height));
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
