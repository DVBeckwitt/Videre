import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../player/views/components/player_modal_back_handler.dart';
import '../../../utils.dart' show selectKeys;
import '../../../utils/motion.dart';

enum _ExitAction { save, discard }

class UnsavedSettingsGuard extends StatefulWidget {
  const UnsavedSettingsGuard({
    super.key,
    required this.changed,
    required this.saving,
    required this.onSave,
    required this.child,
  });

  final bool changed;
  final bool saving;
  final Future<void> Function()? onSave;
  final Widget child;

  @override
  State<UnsavedSettingsGuard> createState() => _UnsavedSettingsGuardState();
}

class _UnsavedSettingsGuardState extends State<UnsavedSettingsGuard> {
  bool _confirming = false;

  Future<void> _confirmExit() async {
    if (_confirming || widget.saving || !widget.changed) return;
    _confirming = true;
    try {
      final locals = AppLocalizations.of(context)!;
      final action = await showDialog<_ExitAction>(
        context: context,
        useRootNavigator: false,
        animationStyle: AppMotion.dialogStyle(context),
        builder: (dialogContext) {
          final navigator = Navigator.of(dialogContext);
          return PlayerModalBackHandler(
            child: Shortcuts(
              shortcuts: {
                for (final key in selectKeys)
                  SingleActivator(key): const ActivateIntent(),
              },
              child: AlertDialog(
                title: Text(locals.settingsSaveChangesTitle),
                actions: [
                  TextButton(
                    autofocus: true,
                    onPressed: () => navigator.pop(),
                    child: Text(locals.settingsKeepEditing),
                  ),
                  TextButton(
                    onPressed: () => navigator.pop(_ExitAction.discard),
                    child: Text(locals.settingsDiscard),
                  ),
                  FilledButton(
                    onPressed: widget.onSave == null
                        ? null
                        : () => navigator.pop(_ExitAction.save),
                    child: Text(locals.save),
                  ),
                ],
              ),
            ),
          );
        },
      );
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      switch (action) {
        case _ExitAction.save:
          await widget.onSave?.call();
        case _ExitAction.discard:
          Navigator.of(context).pop();
        case null:
          break;
      }
    } finally {
      _confirming = false;
    }
  }

  @override
  Widget build(BuildContext context) => PlayerModalBackHandler(
        onBack: () => Navigator.of(context).maybePop(),
        child: PopScope<void>(
          canPop: !widget.saving && !widget.changed,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _confirmExit();
          },
          child: widget.child,
        ),
      );
}
