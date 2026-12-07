import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../utils/full_backup.dart';
import '../../../utils/motion.dart';

enum BackupExportKind { library, full }

Future<BackupExportKind?> chooseBackupExport(BuildContext context) {
  final locals = AppLocalizations.of(context)!;
  return showDialog<BackupExportKind>(
    context: context,
    animationStyle: AppMotion.dialogStyle(context),
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(locals.exportBackup),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(locals.fullBackupTitle),
            subtitle: Text(locals.fullBackupDescription),
            onTap: () => Navigator.pop(context, BackupExportKind.full),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(locals.libraryOnlyBackupTitle),
            subtitle: Text(locals.libraryOnlyBackupDescription),
            onTap: () => Navigator.pop(context, BackupExportKind.library),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(locals.cancel),
        ),
      ],
    ),
  );
}

Future<String?> requestBackupPassword(BuildContext context,
        {required bool creating}) =>
    showDialog<String>(
      context: context,
      animationStyle: AppMotion.dialogStyle(context),
      builder: (_) => _BackupPasswordDialog(creating: creating),
    );

Future<bool> confirmFullBackupRestore(
    BuildContext context, int profiles) async {
  final locals = AppLocalizations.of(context)!;
  return await showDialog<bool>(
        context: context,
        animationStyle: AppMotion.dialogStyle(context),
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(locals.importFullBackup),
          content: Text(locals.fullBackupPreview(profiles)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(locals.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(locals.importFullBackup),
            ),
          ],
        ),
      ) ??
      false;
}

Future<T> withFullBackupProgress<T>(
    BuildContext context, Future<T> Function() operation) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => const PopScope(
      canPop: false,
      child: Center(child: CircularProgressIndicator()),
    ),
  );
  navigator.push(route);
  try {
    return await operation();
  } finally {
    if (navigator.mounted && route.isActive) navigator.removeRoute(route);
  }
}

class _BackupPasswordDialog extends StatefulWidget {
  const _BackupPasswordDialog({required this.creating});

  final bool creating;

  @override
  State<_BackupPasswordDialog> createState() => _BackupPasswordDialogState();
}

class _BackupPasswordDialogState extends State<_BackupPasswordDialog> {
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  String? _error;

  void _submit() {
    final locals = AppLocalizations.of(context)!;
    final password = _password.text;
    if (password.isEmpty ||
        (widget.creating &&
            password.length < FullBackup.minimumPasswordLength) ||
        password.length > FullBackup.maximumPasswordLength) {
      setState(() => _error = widget.creating
          ? locals.fullBackupPasswordLength(FullBackup.minimumPasswordLength)
          : locals.fullBackupPassword);
    } else if (widget.creating && password != _confirmation.text) {
      setState(() => _error = locals.fullBackupPasswordsDiffer);
    } else {
      Navigator.pop(context, password);
    }
  }

  @override
  void dispose() {
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return AlertDialog(
      scrollable: true,
      title: Text(
          widget.creating ? locals.fullBackupTitle : locals.importFullBackup),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.creating) Text(locals.fullBackupPasswordHelp),
          TextField(
            key: const ValueKey('full-backup-password'),
            controller: _password,
            obscureText: true,
            enableSuggestions: false,
            autocorrect: false,
            textInputAction:
                widget.creating ? TextInputAction.next : TextInputAction.done,
            decoration: InputDecoration(
                labelText: locals.fullBackupPassword, errorText: _error),
            onSubmitted: widget.creating ? null : (_) => _submit(),
          ),
          if (widget.creating)
            TextField(
              key: const ValueKey('full-backup-confirm-password'),
              controller: _confirmation,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              textInputAction: TextInputAction.done,
              decoration:
                  InputDecoration(labelText: locals.fullBackupConfirmPassword),
              onSubmitted: (_) => _submit(),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(locals.cancel),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(
              widget.creating ? locals.exportBackup : locals.unlockFullBackup),
        ),
      ],
    );
  }
}
