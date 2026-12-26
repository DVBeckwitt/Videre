import 'package:flutter/widgets.dart';

/// A page can still be current in its own navigator under a root dialog.
Iterable<ModalRoute<dynamic>> enclosingRoutes(
    ModalRoute<dynamic>? route) sync* {
  while (route != null) {
    yield route;
    final navigator = route.navigator;
    route = navigator == null ? null : ModalRoute.of(navigator.context);
  }
}

bool isRouteVisible(ModalRoute<dynamic> route) =>
    enclosingRoutes(route).every((entry) => entry.isCurrent);
