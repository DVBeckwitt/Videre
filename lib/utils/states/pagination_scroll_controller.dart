import 'dart:async';

import 'package:flutter/widgets.dart';

import '../models/paginated_list.dart' show EndPaging;

class PaginationScrollController extends ScrollController {
  PaginationScrollController(
      {this.delay = const Duration(milliseconds: 500), this.endPaging});

  final Duration delay;
  final EndPaging? endPaging;
  Timer? _pending;
  VoidCallback? _stopWaiting;
  bool _atEnd = false;

  bool _nearEnd(ScrollMetrics scroll) =>
      scroll.hasContentDimensions &&
      scroll.hasPixels &&
      scroll.pixels > scroll.minScrollExtent &&
      scroll.pixels >= scroll.maxScrollExtent * 0.9;

  void schedulePage(VoidCallback? load, [ScrollMetrics? metrics]) {
    final scroll = metrics ?? positions.singleOrNull;
    if (load == null || scroll == null || !_nearEnd(scroll)) {
      cancelPage();
      return;
    }
    final paging = metrics == null ? endPaging : null;
    final atEnd = paging != null &&
        scroll.maxScrollExtent > scroll.minScrollExtent &&
        scroll.pixels >= scroll.maxScrollExtent;
    if (_pending?.isActive == true && _atEnd == atEnd) return;
    cancelPage();
    _atEnd = atEnd;

    bool stillInRange() =>
        identical(positions.singleOrNull, scroll) &&
        _nearEnd(scroll) &&
        (!atEnd || scroll.pixels >= scroll.maxScrollExtent);

    _pending = Timer(atEnd ? Duration.zero : delay, () {
      if (paging != null) {
        if (!stillInRange()) return;
        if (!paging.canLoad()) {
          if (!atEnd) return;
          void resume() {
            if (!paging.canLoad()) return;
            cancelPage();
            if (stillInRange()) schedulePage(load);
          }

          paging.visibility.addListener(resume);
          _stopWaiting = () => paging.visibility.removeListener(resume);
          return;
        }
      }
      load();
    });
  }

  void cancelPage() {
    _pending?.cancel();
    _stopWaiting?.call();
    _stopWaiting = null;
  }

  @override
  void detach(ScrollPosition position) {
    if (endPaging != null) cancelPage();
    super.detach(position);
  }

  @override
  void dispose() {
    cancelPage();
    super.dispose();
  }
}
