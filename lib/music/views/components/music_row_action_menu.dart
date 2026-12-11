import 'package:flutter/material.dart';

/// Keeps a row's menu button mounted across rebuilds so holding the row can
/// open the same actions as pressing its menu button.
class MusicRowActionMenu<T> extends StatefulWidget {
  const MusicRowActionMenu({super.key, required this.child});

  final Widget child;

  static GlobalKey<PopupMenuButtonState<T>> keyOf<T>(BuildContext context) =>
      context.findAncestorStateOfType<_MusicRowActionMenuState<T>>()!._actions;

  @override
  State<MusicRowActionMenu<T>> createState() => _MusicRowActionMenuState<T>();
}

class _MusicRowActionMenuState<T> extends State<MusicRowActionMenu<T>> {
  final _actions = GlobalKey<PopupMenuButtonState<T>>();

  @override
  Widget build(BuildContext context) => widget.child;
}
