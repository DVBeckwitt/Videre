import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../desktop/platform.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../network/instance_certificates.dart';
import '../../../utils.dart' show selectKeyShortcuts;
import '../../../utils/motion.dart';

Future<void> showInstanceCertificates(BuildContext context) {
  final certificates = InstanceCertificates.instance;
  final locals = AppLocalizations.of(context)!;
  return showDialog<void>(
    context: context,
    animationStyle: AppMotion.dialogStyle(context),
    builder: (context) => Shortcuts(
      shortcuts: selectKeyShortcuts,
      child: ListenableBuilder(
        listenable: certificates,
        builder: (context, _) => AlertDialog(
          scrollable: true,
          title: Text(locals.instanceCertificates),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (certificates.origins.isEmpty)
                  Text(locals.instanceCertificatesEmpty),
                for (final origin in certificates.origins)
                  ListTile(
                    title: Text(origin, textDirection: TextDirection.ltr),
                    onTap: () => showInstanceCertificate(context, origin),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(context).pop(),
              child: Text(locals.ok),
            ),
          ],
        ),
      ),
    ),
  );
}

Future<void> showInstanceCertificate(BuildContext context, String origin) =>
    showDialog<void>(
      context: context,
      animationStyle: AppMotion.dialogStyle(context),
      builder: (_) => Shortcuts(
        shortcuts: selectKeyShortcuts,
        child: _InstanceCertificateDialog(origin, () => context.mounted),
      ),
    );

class _InstanceCertificateDialog extends StatefulWidget {
  final String origin;
  final bool Function() isActive;

  const _InstanceCertificateDialog(this.origin, this.isActive);

  @override
  State<_InstanceCertificateDialog> createState() =>
      _InstanceCertificateDialogState();
}

class _InstanceCertificateDialogState
    extends State<_InstanceCertificateDialog> {
  final certificates = InstanceCertificates.instance;
  late final current = certificates.fingerprintFor(widget.origin);
  String? pem;
  String? fingerprint;
  String? error;
  bool removing = false;
  bool busy = false;

  bool get isOpen => mounted && ModalRoute.of(context)?.isCurrent == true;

  Future<void> readCertificate({required bool paste}) async {
    if (busy) return;
    final locals = AppLocalizations.of(context)!;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final candidate = paste
          ? (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? ''
          : await certificates.pickCertificate();
      if (candidate == null || !isOpen) return;
      final digest = InstanceCertificates.fingerprint(candidate);
      if (digest == current) {
        error = locals.instanceCertificateUnchanged;
      } else {
        pem = candidate;
        fingerprint = digest;
      }
    } catch (_) {
      error = locals.instanceCertificateInvalid;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save() async {
    if (!isOpen || busy) return;
    final locals = AppLocalizations.of(context)!;
    if (!widget.isActive() ||
        current != certificates.fingerprintFor(widget.origin)) {
      setState(() => error = locals.instanceCertificateChanged);
      return;
    }
    setState(() => busy = true);
    try {
      await certificates.setCertificate(widget.origin, pem);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          error = locals.instanceCertificateSaveFailed;
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final confirming = removing || pem != null;
    final digest = fingerprint ?? current;
    return PopScope(
      canPop: !busy || !confirming,
      child: AlertDialog(
        scrollable: true,
        title: Text(locals.instanceCertificate),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Text(widget.origin,
                  textDirection: TextDirection.ltr,
                  style: Theme.of(context).textTheme.titleMedium),
              if (digest != null) ...[
                Text(pem == null
                    ? locals.instanceCertificateCurrent
                    : locals.instanceCertificateVerify),
                Text(digest,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(fontFamily: 'monospace')),
              ],
              if (confirming)
                Text(locals.instanceCertificateScope)
              else ...[
                Text(isLinuxDesktop
                    ? locals.desktopCertificateHelp
                    : locals.instanceCertificateHelp),
                OutlinedButton.icon(
                  autofocus: true,
                  onPressed: busy ? null : () => readCertificate(paste: false),
                  icon: const Icon(Icons.file_open_outlined),
                  label: Text(locals.instanceCertificateChoose),
                ),
                OutlinedButton.icon(
                  onPressed: busy ? null : () => readCertificate(paste: true),
                  icon: const Icon(Icons.content_paste),
                  label: Text(locals.instanceCertificatePaste),
                ),
                if (current != null)
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => setState(() {
                              removing = true;
                              error = null;
                            }),
                    child: Text(locals.instanceCertificateRemove),
                  ),
              ],
              if (error case final message?)
                Text(message,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: ValueKey(confirming),
            autofocus: confirming,
            onPressed:
                confirming && busy ? null : () => Navigator.of(context).pop(),
            child: Text(locals.cancel),
          ),
          if (confirming)
            FilledButton(
              onPressed: busy ? null : save,
              child: Text(removing
                  ? locals.instanceCertificateRemove
                  : current == null
                      ? locals.instanceCertificateTrust
                      : locals.instanceCertificateReplace),
            ),
        ],
      ),
    );
  }
}
