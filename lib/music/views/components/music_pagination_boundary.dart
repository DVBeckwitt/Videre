import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Delivers scroll and focus changes after layout, when even footers first
/// built by a fast scroll have their final positions.
class MusicPaginationScrollRegion extends StatefulWidget {
  const MusicPaginationScrollRegion({super.key, required this.child});

  final Widget child;

  @override
  State<MusicPaginationScrollRegion> createState() =>
      _MusicPaginationScrollRegionState();
}

class _MusicPaginationScrollRegionState
    extends State<MusicPaginationScrollRegion> {
  final _footers = <_MusicPaginationBoundaryState>{};
  final _advanced = <BuildContext>{};
  bool _focusMoved = false;
  bool _scheduled = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_onFocus);
  }

  void _onFocus() {
    _focusMoved = true;
    _schedule();
  }

  bool _onScroll(ScrollNotification event) {
    final delta = switch (event) {
      ScrollUpdateNotification() => event.scrollDelta,
      OverscrollNotification() => event.overscroll,
      _ => null,
    };
    final source = event.context;
    if (source != null &&
        delta != null &&
        event.metrics.axis == Axis.vertical) {
      if (delta > 0) {
        _advanced.add(source);
        _schedule();
      } else if (delta < 0) {
        _advanced.remove(source);
      }
    }
    return false;
  }

  void _schedule() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      for (final footer in _footers) {
        if (footer.widget.onNearEnd == null) continue;
        final scrollable = Scrollable.of(footer.context);
        final scrolled = _advanced.contains(scrollable.notificationContext);
        if (scrolled || _focusMoved) footer.check(scrolled, _focusMoved);
      }
      _focusMoved = false;
      _advanced.clear();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onFocus);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: widget.child,
      );
}

/// Prefetches when the user scrolls or moves focus toward this section's footer.
/// Merely laying out a short result list leaves its manual action available.
class MusicPaginationBoundary extends StatefulWidget {
  const MusicPaginationBoundary({
    super.key,
    required this.onNearEnd,
    required this.child,
  });

  final VoidCallback? onNearEnd;
  final Widget child;

  /// A response inserting rows before a later section must not displace the
  /// user's reading position or focused row. Capture the boundary before its
  /// button is replaced by a loading indicator.
  static bool Function() guardSectionAppend(BuildContext footerContext) {
    final scrollable = Scrollable.of(footerContext);
    final position = scrollable.position;
    final footer = footerContext.findRenderObject();
    if (footer is! RenderBox || !footer.attached || !footer.hasSize) {
      return () => false;
    }
    final viewport = RenderAbstractViewport.of(footer);
    final bounds = _viewportBounds(footer, viewport);
    final start = position.pixels + bounds.top;
    final end = position.pixels + bounds.bottom;
    return () {
      if (!scrollable.mounted ||
          !identical(scrollable.position, position) ||
          !viewport.attached ||
          position.pixels >= end) {
        return false;
      }
      final focus =
          FocusManager.instance.primaryFocus?.context?.findRenderObject();
      if (focus == null ||
          !focus.attached ||
          !identical(RenderAbstractViewport.maybeOf(focus), viewport)) {
        return true;
      }
      final center = _viewportBounds(focus, viewport).center;
      return position.pixels + center.dy < start ||
          (footer.attached &&
              _viewportBounds(footer, viewport).contains(center));
    };
  }

  @override
  State<MusicPaginationBoundary> createState() =>
      _MusicPaginationBoundaryState();
}

class _MusicPaginationBoundaryState extends State<MusicPaginationBoundary> {
  static const _prefetchDistance = 180.0;
  _MusicPaginationScrollRegionState? _region;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _region?._footers.remove(this);
    _region =
        context.findAncestorStateOfType<_MusicPaginationScrollRegionState>();
    _region!._footers.add(this);
  }

  void check(bool scrolled, bool focusMoved) {
    if (!TickerMode.of(context) || ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final footer = context.findRenderObject();
    if (footer is! RenderBox || !footer.attached || !footer.hasSize) return;
    final viewport = RenderAbstractViewport.maybeOf(footer);
    if (viewport == null) return;
    final footerBounds = _viewportBounds(footer, viewport);
    final focus =
        FocusManager.instance.primaryFocus?.context?.findRenderObject();
    if (focus != null &&
        focus.attached &&
        identical(RenderAbstractViewport.maybeOf(focus), viewport)) {
      final row = _viewportBounds(focus, viewport);
      // Keep the focused manual action available for deliberate activation.
      if (footerBounds.contains(row.center)) return;
      final gap = footerBounds.top - row.bottom;
      if (focusMoved && gap >= -1 && gap <= _prefetchDistance) {
        widget.onNearEnd?.call();
        return;
      }
    }
    if (scrolled &&
        footerBounds.top >= viewport.paintBounds.top &&
        footerBounds.top <= viewport.paintBounds.bottom + _prefetchDistance) {
      widget.onNearEnd?.call();
    }
  }

  @override
  void dispose() {
    _region?._footers.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

Rect _viewportBounds(RenderObject box, RenderAbstractViewport viewport) =>
    MatrixUtils.transformRect(box.getTransformTo(viewport), box.paintBounds);
