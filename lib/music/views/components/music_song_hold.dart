import 'package:clipious/desktop/platform.dart';
import 'package:clipious/main.dart' show isTv;
import 'package:clipious/utils.dart' show isOk;
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Opens song actions on desktop secondary click or a held TV Select.
/// The row supplies its ordinary touch gestures and keyboard activation.
/// Key recycled list rows by recording or occurrence to cancel a pending hold
/// when the row is replaced.
class MusicSongHold extends StatefulWidget {
  const MusicSongHold(
      {super.key, required this.onHold, this.onActivate, required this.child});

  final VoidCallback? onHold;
  final VoidCallback? onActivate;
  final Widget child;

  @override
  State<MusicSongHold> createState() => _MusicSongHoldState();
}

class _MusicSongHoldState extends State<MusicSongHold> {
  FocusNode? _pressedNode;
  PhysicalKeyboardKey? _pressedKey;
  Duration _started = Duration.zero;
  bool _repeated = false;

  void _clearPress() {
    _pressedNode?.removeListener(_watchFocus);
    _pressedNode = null;
    _pressedKey = null;
    _repeated = false;
  }

  void _watchFocus() {
    if (_pressedNode?.hasPrimaryFocus != true) _clearPress();
  }

  @override
  void didUpdateWidget(MusicSongHold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onHold == null || !isTv) _clearPress();
  }

  @override
  void dispose() {
    _clearPress();
    super.dispose();
  }

  KeyEventResult _key(FocusNode boundary, KeyEvent event) {
    final hold = widget.onHold;
    if (hold == null ||
        !isOk(event.logicalKey, physicalKeyboardKey: event.physicalKey)) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus;
    // A trailing button is inside the row's own focusable InkWell. Leave
    // that button's Select handling alone.
    if (focus == null ||
        focus.ancestors
            .takeWhile((node) => node != boundary)
            .any((node) => node.canRequestFocus && !node.skipTraversal)) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent && !event.synthesized) {
      _clearPress();
      _pressedNode = focus..addListener(_watchFocus);
      _pressedKey = event.physicalKey;
      _started = event.timeStamp;
    } else if (_pressedNode == focus && _pressedKey == event.physicalKey) {
      if (event is KeyRepeatEvent && !event.synthesized) _repeated = true;
      if (event is KeyUpEvent) {
        final held =
            _repeated || event.timeStamp - _started >= kLongPressTimeout;
        _clearPress();
        if (!event.synthesized) {
          if (held) {
            hold();
          } else if (widget.onActivate case final activate?) {
            activate();
          } else if (focus.context case final context?) {
            Actions.maybeInvoke(context, const ActivateIntent());
          }
        }
      }
    }
    // Ignore an orphaned release or repeat after focus changes. Neither
    // should start playback through an ancestor's activation shortcut.
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    if (isTv) {
      return Focus(
        canRequestFocus: false,
        skipTraversal: true,
        includeSemantics: false,
        onKeyEvent: _key,
        child: widget.child,
      );
    }
    if (!isLinuxDesktop) return widget.child;
    return GestureDetector(
      onSecondaryTap: widget.onHold,
      excludeFromSemantics: true,
      child: widget.child,
    );
  }
}
