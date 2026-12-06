import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/widgets.dart';

class ActiveTabRefreshController {
  final _content = <String, Set<_ActiveTabRefreshState>>{};
  final _refreshing = <String>{};

  Future<void> refresh(String routeName) async {
    final content = _content[routeName]?.toList();
    if (content == null) return;

    for (final entry in content) {
      if (entry.mounted) entry._scrollToTop();
    }
    if (!_refreshing.add(routeName)) return;
    try {
      await Future.wait([
        for (final entry in content)
          if (entry.mounted && entry.widget.onRefresh != null)
            Future<void>.sync(entry.widget.onRefresh!),
      ]);
    } finally {
      _refreshing.remove(routeName);
    }
  }
}

class ActiveTabRefreshScope extends InheritedWidget {
  final ActiveTabRefreshController controller;

  const ActiveTabRefreshScope({
    super.key,
    required this.controller,
    required super.child,
  });

  @override
  bool updateShouldNotify(ActiveTabRefreshScope oldWidget) =>
      controller != oldWidget.controller;
}

/// Registers mounted content in its tab without recreating the page on refresh.
class ActiveTabRefresh extends StatefulWidget {
  final ScrollController? scrollController;
  final VoidCallback? onScrollToTop;
  final FutureOr<void> Function()? onRefresh;
  final Widget child;

  const ActiveTabRefresh({
    super.key,
    this.scrollController,
    this.onScrollToTop,
    this.onRefresh,
    required this.child,
  });

  @override
  State<ActiveTabRefresh> createState() => _ActiveTabRefreshState();
}

class _ActiveTabRefreshState extends State<ActiveTabRefresh> {
  ActiveTabRefreshController? _controller;
  String? _routeName;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = context
        .dependOnInheritedWidgetOfExactType<ActiveTabRefreshScope>()
        ?.controller;
    final routeName = controller != null && TickerMode.of(context)
        ? context
            .dependOnInheritedWidgetOfExactType<RouteDataScope>()
            ?.routeData
            .name
        : null;
    if (_controller == controller && _routeName == routeName) return;
    _unregister();
    if (controller == null || routeName == null) return;
    _controller = controller;
    _routeName = routeName;
    controller._content.putIfAbsent(routeName, () => {}).add(this);
  }

  void _unregister() {
    final controller = _controller;
    final routeName = _routeName;
    if (controller == null || routeName == null) return;
    final entries = controller._content[routeName]!;
    entries.remove(this);
    if (entries.isEmpty) controller._content.remove(routeName);
    _controller = null;
    _routeName = null;
  }

  void _scrollToTop() {
    final scrollController = widget.scrollController;
    if (scrollController != null) jumpToScrollStart(scrollController);
    widget.onScrollToTop?.call();
  }

  @override
  void dispose() {
    _unregister();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

void jumpToScrollStart(ScrollController controller) {
  for (final position in controller.positions) {
    if (position.hasPixels &&
        position.hasContentDimensions &&
        position.pixels != position.minScrollExtent) {
      position.jumpTo(position.minScrollExtent);
    }
  }
}
