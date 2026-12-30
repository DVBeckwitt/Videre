import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../network/nerdvpn_access.dart';
import '../../../utils.dart';
import '../../../utils/motion.dart';
import '../../../utils/string.dart';
import '../../../utils/views/route_visibility.dart';
import '../../../utils/views/tv/components/tv_button.dart';
import '../../../utils/views/tv/components/tv_text_field.dart';
import '../../../utils/views/tv/components/tv_overscan.dart';
import '../../models/errors/instance_connection_probe_failure.dart';
import '../../services/gateway_auth.dart';
import '../../states/server_settings.dart';
import 'instance_connection_probe_message.dart';

class _AccountForm extends StatefulWidget {
  const _AccountForm(this.builder);

  final Widget Function(BuildContext, _AccountFormState) builder;

  @override
  State<_AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends State<_AccountForm> {
  final first = TextEditingController();
  final second = TextEditingController();
  bool submitting = false;

  Future<void> submit(
      FutureOr<void> Function(BuildContext, String, String) onOk) async {
    if (submitting || !isRouteVisible(ModalRoute.of(context)!)) return;
    setState(() => submitting = true);
    try {
      await onOk(context, first.text, second.text);
    } finally {
      if (mounted) setState(() => submitting = false);
    }
  }

  @override
  void dispose() {
    first.dispose();
    second.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, this);
}

Future<void> showServerKeyValueDialog(
  BuildContext context, {
  required String field1Title,
  required String field2Title,
  bool field1Secret = false,
  bool field2Secret = false,
  List<String>? field1AutofillHints,
  List<String>? field2AutofillHints,
  required String okText,
  required FutureOr<void> Function(BuildContext, String, String) onOk,
  bool television = false,
  bool fullScreenTv = false,
}) {
  assert(!fullScreenTv || television);
  final form = _AccountForm((context, state) {
    final locals = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    Widget field(TextEditingController controller, String title, bool secret,
        List<String>? hints) {
      final decoration = InputDecoration(
          label: Text(title,
              style: fullScreenTv ? TextStyle(color: colors.secondary) : null));
      if (!television) {
        return TextField(
            controller: controller,
            autocorrect: false,
            autofillHints: hints,
            obscureText: secret,
            decoration: decoration);
      }
      final input = TvTextField(
          leading: fullScreenTv
              ? Icon(secret ? Icons.password : Icons.person,
                  color: colors.secondary)
              : null,
          autofocus: fullScreenTv && controller == state.first,
          textInputAction: fullScreenTv ? TextInputAction.next : null,
          controller: controller,
          autocorrect: false,
          autofillHints: hints,
          obscureText: secret,
          decoration: decoration);
      return fullScreenTv
          ? Padding(padding: const EdgeInsets.all(8), child: input)
          : input;
    }

    Widget button(String label, VoidCallback? onPressed) => television
        ? TvButton(
            unfocusedColor: fullScreenTv ? null : Colors.transparent,
            onPressed: onPressed == null ? null : (_) => onPressed(),
            child: Padding(
              padding: EdgeInsets.symmetric(
                  vertical: 8, horizontal: fullScreenTv ? 16 : 8),
              child: Text(label),
            ))
        : TextButton(onPressed: onPressed, child: Text(label));

    final fields = [
      field(state.first, field1Title, field1Secret, field1AutofillHints),
      field(state.second, field2Title, field2Secret, field2AutofillHints),
    ];
    final actions = [
      button(locals.cancel, () => Navigator.of(context).pop()),
      button(okText, state.submitting ? null : () => state.submit(onOk)),
    ];
    if (fullScreenTv) {
      return Scaffold(
          body: TvOverscan(
              child: Column(children: [
        Expanded(child: ListView(children: fields)),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          for (final action in actions)
            Padding(padding: const EdgeInsets.all(16), child: action),
        ]),
      ])));
    }
    return AlertDialog(
      scrollable: !television,
      insetPadding: television
          ? null
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 12),
      contentPadding:
          television ? null : const EdgeInsets.fromLTRB(24, 16, 24, 8),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment:
            television ? CrossAxisAlignment.center : CrossAxisAlignment.stretch,
        children: [
          ...fields,
          if (!television) ...[
            const SizedBox(height: 8),
            OverflowBar(
                alignment: MainAxisAlignment.end,
                overflowAlignment: OverflowBarAlignment.end,
                children: actions),
          ],
        ],
      ),
      actions: television
          ? [Row(mainAxisAlignment: MainAxisAlignment.end, children: actions)]
          : null,
    );
  });
  if (fullScreenTv) {
    return Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => form));
  }
  return showDialog<void>(
      context: context,
      useRootNavigator: false,
      animationStyle: AppMotion.dialogStyle(context),
      builder: (_) => form);
}

Future<void> showServerCookieLoginDialog(BuildContext context,
    {bool television = false}) {
  final locals = AppLocalizations.of(context)!;
  final cubit = context.read<ServerSettingsCubit>();
  return showServerKeyValueDialog(context,
      television: television,
      fullScreenTv: television,
      field1Title: locals.username,
      field2Title: locals.password,
      field1AutofillHints: const [AutofillHints.username, AutofillHints.email],
      field2AutofillHints: const [AutofillHints.password],
      field2Secret: true,
      okText: locals.ok, onOk: (form, username, password) async {
    if (cubit.isClosed || cubit.state.authenticating) return;
    final route = ModalRoute.of(form)!;
    try {
      await cubit.logInWithCookie(username, password);
    } catch (error) {
      if (!form.mounted || !isRouteVisible(route)) return;
      final message = error is TlsException
          ? locals.instanceCertificateLoginFailed
          : locals.accountActionFailed;
      if (television) {
        await showTvAlertdialog(form, locals.error,
            [Text(message, style: Theme.of(form).textTheme.titleLarge)]);
      } else {
        await showAlertDialog(form, locals.error, [Text(message)]);
      }
      return;
    }
    if (form.mounted && isRouteVisible(route)) Navigator.of(form).pop();
  });
}

Future<void> showServerBasicAuthDialog(
    BuildContext context, Future<void> Function(String, String) saveHeader,
    {bool television = false}) {
  final locals = AppLocalizations.of(context)!;
  return showServerKeyValueDialog(context,
      television: television,
      field1Title: locals.username,
      field2Title: locals.password,
      field1AutofillHints: const [AutofillHints.username, AutofillHints.email],
      field2AutofillHints: const [AutofillHints.password],
      field2Secret: true,
      okText: locals.add, onOk: (dialogContext, username, password) async {
    await runServerAccountAction(dialogContext, () async {
      final credentials = encodeBase64('$username:$password');
      await saveHeader('Authorization', 'Basic $credentials');
      if (dialogContext.mounted &&
          ModalRoute.of(dialogContext)?.isCurrent == true) {
        Navigator.of(dialogContext).pop();
      }
    }, television: television);
  });
}

void showServerHeaderDialog(BuildContext context, {bool television = false}) {
  final locals = AppLocalizations.of(context)!;
  showServerKeyValueDialog(context,
      television: television,
      field1Title: locals.name,
      field2Title: locals.value,
      okText: locals.add, onOk: (dialogContext, key, value) async {
    final cubit = context.read<ServerSettingsCubit>();
    if (NerdVpnAccess.supports(cubit.state.server) &&
        NerdVpnAccess.isKeyHeader(key) &&
        !NerdVpnAccess.isValidKey(value)) {
      if (television) {
        showTvAlertdialog(
            dialogContext, locals.error, [Text(locals.nerdVpnKeyInvalid)]);
      } else {
        await showAlertDialog(
            dialogContext, locals.error, [Text(locals.nerdVpnKeyInvalid)]);
      }
      return;
    }
    await runServerAccountAction(dialogContext, () async {
      await cubit.addHeader(key, value);
      if (dialogContext.mounted &&
          ModalRoute.of(dialogContext)?.isCurrent == true) {
        Navigator.of(dialogContext).pop();
      }
    }, television: television);
  });
}

Future<void> runServerAccountAction(
    BuildContext context, Future<void> Function() action,
    {bool television = false}) async {
  try {
    await action();
  } catch (error) {
    if (error is InstanceConnectionProbeCancelled ||
        (error is NerdVpnAccessRequired && error.state == 'superseded')) {
      return;
    }
    if (!context.mounted) return;
    final route = ModalRoute.of(context);
    if (route != null && !isRouteVisible(route)) return;
    final locals = AppLocalizations.of(context)!;
    final approvalPending =
        error is NerdVpnAccessRequired && error.state == 'waiting';
    final title =
        approvalPending ? locals.nerdVpnApprovalPending : locals.error;
    final message = Text(approvalPending
        ? locals.nerdVpnAccessPending
        : switch (error) {
            InstanceConnectionProbeFailure() =>
              '${locals.nerdVpnNewKeyCheckFailed}\n'
                  '${instanceConnectionProbeMessage(locals, error)}',
            GatewaySignInFailed() => error.localizedMessage(locals),
            GatewayUnsupported() || NerdVpnAccessRequired() => error.toString(),
            _ => locals.accountActionFailed,
          });
    if (television) {
      await showTvAlertdialog(context, title, [message]);
    } else {
      await showAlertDialog(context, title, [message]);
    }
  }
}
