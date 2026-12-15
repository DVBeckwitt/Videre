import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:river_player/river_player.dart';

/// Reports the laid-out area occupied by controls at the bottom of Watch.
class WatchCaptionClearance extends SingleChildRenderObjectWidget {
  final BetterPlayerController? controller;
  final EdgeInsets safeInsets;
  final EdgeInsets padding;
  final bool reserveChildHeight;

  const WatchCaptionClearance({
    super.key,
    required super.child,
    required this.controller,
    this.safeInsets = EdgeInsets.zero,
    this.padding = EdgeInsets.zero,
    this.reserveChildHeight = true,
  });

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderWatchCaptionClearance(
          controller, safeInsets, reserveChildHeight, padding);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderWatchCaptionClearance)
      ..padding = padding
      ..update(controller, safeInsets, reserveChildHeight);
  }
}

class _RenderWatchCaptionClearance extends RenderPadding {
  _RenderWatchCaptionClearance(this._controller, this._safeInsets,
      this._reserveChildHeight, EdgeInsets padding)
      : super(padding: padding);

  BetterPlayerController? _controller;
  EdgeInsets _safeInsets;
  bool _reserveChildHeight;
  EdgeInsets? _lastInsets;

  void update(BetterPlayerController? controller, EdgeInsets safeInsets,
      bool reserveChildHeight) {
    if (controller == _controller &&
        safeInsets == _safeInsets &&
        reserveChildHeight == _reserveChildHeight) {
      return;
    }
    _controller = controller;
    _safeInsets = safeInsets;
    _reserveChildHeight = reserveChildHeight;
    _lastInsets = null;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    super.performLayout();
    final controller = _controller;
    if (controller == null) return;
    final insets = _safeInsets.copyWith(
        bottom: _safeInsets.bottom + (_reserveChildHeight ? size.height : 0));
    if (insets == _lastInsets) return;
    _lastInsets = insets;
    // The subtitle drawer is a sibling and may only rebuild after layout.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached &&
          identical(controller, _controller) &&
          insets == _lastInsets) {
        controller.setSubtitleControlInsets(insets);
      }
    });
  }
}
