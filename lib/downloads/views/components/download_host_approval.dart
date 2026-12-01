import 'dart:async';

import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../utils.dart' show selectKeys;
import '../../../utils/motion.dart';
import '../../models/download_host_approval.dart';

Future<DownloadHostApproval?> showDownloadHostApproval(
    BuildContext context, Uri origin,
    {Future<void>? cancelled}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<DownloadHostApproval>(
    context: context,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    barrierColor: DialogTheme.of(context).barrierColor ?? Colors.black54,
    traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
    animationStyle: AppMotion.dialogStyle(context),
    builder: (context) {
      final locals = AppLocalizations.of(context)!;
      final dialog = ModalRoute.of(context)!;
      void respond([DownloadHostApproval? choice]) {
        if (dialog.isCurrent) navigator.pop(choice);
      }

      return Shortcuts(
        shortcuts: {
          for (final key in selectKeys)
            SingleActivator(key): const ActivateIntent(),
        },
        child: AlertDialog(
          scrollable: true,
          title: Text(locals.downloadHostApprovalTitle),
          content: Text(locals.downloadHostApprovalMessage(origin.origin)),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: respond,
              child: Text(locals.cancel),
            ),
            TextButton(
              onPressed: () => respond(DownloadHostApproval.once),
              child: Text(locals.downloadHostAllowOnce),
            ),
            TextButton(
              onPressed: () => respond(DownloadHostApproval.always),
              child: Text(locals.downloadHostAlwaysAllow),
            ),
          ],
        ),
      );
    },
  );
  final cancellation = cancelled?.asStream().listen((_) {
    if (route.isActive) navigator.removeRoute(route);
  });
  try {
    return await navigator.push(route);
  } finally {
    unawaited(cancellation?.cancel());
  }
}
