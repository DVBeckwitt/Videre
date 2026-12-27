import 'dart:async';

import 'package:flutter/widgets.dart';

class PaginationScrollController extends ScrollController {
  PaginationScrollController({this.delay = const Duration(milliseconds: 500)});

  final Duration delay;
  Timer? _pending;

  void schedulePage(VoidCallback? load, [ScrollMetrics? metrics]) {
    final scroll = metrics ?? positions.singleOrNull;
    if (load == null ||
        scroll == null ||
        !scroll.hasContentDimensions ||
        !scroll.hasPixels ||
        scroll.pixels <= scroll.minScrollExtent ||
        scroll.pixels < scroll.maxScrollExtent * 0.9) {
      cancelPage();
    } else if (_pending?.isActive != true) {
      _pending = Timer(delay, load);
    }
  }

  void cancelPage() => _pending?.cancel();

  @override
  void dispose() {
    cancelPage();
    super.dispose();
  }
}
