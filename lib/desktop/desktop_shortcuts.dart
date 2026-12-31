import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/generated/app_localizations.dart';

enum DesktopCommand {
  search,
  queue,
  settings,
  shortcuts,
  back,
  closePanel,
  playPause,
  seekBack,
  seekForward,
  quieter,
  louder,
  fullscreen,
}

const _keys = <SingleActivator, DesktopCommand>{
  SingleActivator(LogicalKeyboardKey.keyL, control: true):
      DesktopCommand.search,
  SingleActivator(LogicalKeyboardKey.keyJ, control: true): DesktopCommand.queue,
  SingleActivator(LogicalKeyboardKey.comma, control: true):
      DesktopCommand.settings,
  SingleActivator(LogicalKeyboardKey.slash, control: true):
      DesktopCommand.shortcuts,
  SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): DesktopCommand.back,
  SingleActivator(LogicalKeyboardKey.escape): DesktopCommand.closePanel,
  SingleActivator(LogicalKeyboardKey.space): DesktopCommand.playPause,
  SingleActivator(LogicalKeyboardKey.arrowLeft): DesktopCommand.seekBack,
  SingleActivator(LogicalKeyboardKey.arrowRight): DesktopCommand.seekForward,
  SingleActivator(LogicalKeyboardKey.arrowDown): DesktopCommand.quieter,
  SingleActivator(LogicalKeyboardKey.arrowUp): DesktopCommand.louder,
  SingleActivator(LogicalKeyboardKey.f11): DesktopCommand.fullscreen,
};

class DesktopShortcuts extends StatelessWidget {
  const DesktopShortcuts(
      {super.key, required this.child, required this.onCommand});
  final Widget child;
  final bool Function(DesktopCommand) onCommand;

  @override
  Widget build(BuildContext context) => Focus(
        autofocus: true,
        skipTraversal: true,
        onKeyEvent: (node, event) {
          if (event is KeyUpEvent) return KeyEventResult.ignored;
          final keyboard = HardwareKeyboard.instance;
          final focused = FocusManager.instance.primaryFocus?.context;
          if (focused?.findAncestorStateOfType<EditableTextState>() != null &&
              !keyboard.isControlPressed &&
              !keyboard.isAltPressed) {
            return KeyEventResult.ignored;
          }
          for (final shortcut in _keys.entries) {
            if (!shortcut.key.accepts(event, keyboard)) continue;
            if (event is KeyRepeatEvent &&
                !const {
                  DesktopCommand.seekBack,
                  DesktopCommand.seekForward,
                  DesktopCommand.quieter,
                  DesktopCommand.louder,
                }.contains(shortcut.value)) {
              return KeyEventResult.handled;
            }
            if (onCommand(shortcut.value)) return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: child,
      );
}

Future<void> showDesktopShortcuts(BuildContext context) {
  final strings = AppLocalizations.of(context)!;
  final material = MaterialLocalizations.of(context);
  final actions = {
    'Ctrl+L': strings.search,
    'Ctrl+J': strings.desktopToggleQueue,
    'Ctrl+,': strings.settings,
    'Ctrl+/': strings.desktopShortcuts,
    'Alt+←': material.backButtonTooltip,
    'Esc': strings.desktopClosePanel,
    'Space': strings.desktopPlayPause,
    '←': strings.desktopSeekBackward,
    '→': strings.desktopSeekForward,
    '↓ / ↑': strings.desktopVolume,
    'F11': strings.desktopFullscreen,
  };
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(strings.desktopShortcuts),
      scrollable: true,
      content: SizedBox(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final item in actions.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(children: [
                Expanded(child: Text(item.value)),
                const SizedBox(width: 16),
                Text(item.key, style: Theme.of(context).textTheme.labelLarge),
              ]),
            ),
        ]),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(material.closeButtonLabel)),
      ],
    ),
  );
}
