import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../main.dart';
import '../../../network/nerdvpn_access.dart';
import '../../../router.dart';
import '../../../utils/motion.dart';
import '../../../utils/views/components/external_link.dart';
import '../../../videos/services/watch_history.dart' show hasHistoryAccount;
import '../../models/db/server.dart';
import '../../models/errors/instance_connection_probe_failure.dart';
import 'instance_connection_probe_message.dart';
import 'nerdvpn_api_key_setup.dart';

class NerdVpnAccessSettings extends StatefulWidget {
  final Server account;
  final bool authenticating;
  final Future<bool> Function() onCheck;
  final Future<void> Function(String key) onSaveKey;
  final Future<void> Function()? onSignIn;

  const NerdVpnAccessSettings({
    super.key,
    required this.account,
    required this.authenticating,
    required this.onCheck,
    required this.onSaveKey,
    this.onSignIn,
  });

  @override
  State<NerdVpnAccessSettings> createState() => _NerdVpnAccessSettingsState();
}

class _NerdVpnAccessSettingsState extends State<NerdVpnAccessSettings> {
  late Future<NerdVpnAccessStatus> _status;
  bool _busy = false;
  bool _failed = false;
  bool _keyVerified = false;
  bool _savedCheckFailed = false;
  int _operation = 0;
  NerdVpnAccessRequired? _checkLimit;
  ({InstanceConnectionProbeFailure failure, bool checking})? _probeFailure;

  @override
  void initState() {
    super.initState();
    _status = NerdVpnAccess.instance.status(widget.account);
  }

  @override
  void didUpdateWidget(NerdVpnAccessSettings oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.account;
    final account = widget.account;
    final changedAccount = previous.profileId != account.profileId ||
        previous.accountId != account.accountId ||
        previous.url != account.url;
    // Invalidate old feedback when an external action starts. By the time the
    // parent renders the end of our own action, _run may already have its result.
    final startedOtherAction =
        !oldWidget.authenticating && widget.authenticating && !_busy;
    if (changedAccount || startedOtherAction) _clearFeedback();
    if (changedAccount) {
      _operation++;
      _busy = false;
    }
    final finishedAuthentication =
        oldWidget.authenticating && !widget.authenticating;
    if (oldWidget.account != widget.account || finishedAuthentication) {
      _status = NerdVpnAccess.instance.status(widget.account);
    }
  }

  void _clearFeedback() {
    _failed = false;
    _keyVerified = false;
    _savedCheckFailed = false;
    _checkLimit = null;
    _probeFailure = null;
  }

  Future<void> _run(Future<bool> Function() action,
      {bool checking = false}) async {
    if (_busy || widget.authenticating) return;
    final operation = ++_operation;
    bool current() => mounted && operation == _operation;
    setState(() {
      _busy = true;
      _failed = false;
      _keyVerified = false;
      _checkLimit = null;
      if (!_savedCheckFailed) _probeFailure = null;
    });
    try {
      final verified = await action();
      if (current()) {
        _keyVerified = verified;
        _savedCheckFailed = false;
        _probeFailure = null;
      }
    } on InstanceConnectionProbeCancelled {
      // A newer account, credential or connection owns this result.
      if (current()) _clearFeedback();
    } on InstanceConnectionProbeFailure catch (error) {
      if (current()) {
        _probeFailure = (failure: error, checking: checking);
        if (checking) _savedCheckFailed = true;
      }
    } on NerdVpnAccessRequired catch (error) {
      if (current()) {
        if (error.state == 'rateLimited' || error.retryAt != null) {
          _checkLimit = error;
        } else if (error.state == 'superseded') {
          _clearFeedback();
        } else {
          _failed = true;
        }
      }
    } catch (_) {
      if (current()) _failed = true;
    } finally {
      if (current()) {
        setState(() {
          _busy = false;
          _status = NerdVpnAccess.instance.status(widget.account);
        });
      }
    }
  }

  Future<void> _preferences() async {
    final account = widget.account;
    if (isNerdVpnOnionUrl(account.url)) {
      await openNerdVpnPreferences(context, account.url,
          isCurrent: () => mounted && widget.account == account);
      return;
    }
    final url = Uri.parse(account.url)
        .replace(path: '/preferences', fragment: 'api-access');
    final locals = AppLocalizations.of(context)!;
    await openExternalLink(context, url,
        title: locals.nerdVpnPreferences,
        isCurrent: () => mounted && widget.account == account);
  }

  Future<void> _enterKey() async {
    final account = widget.account;
    final saveKey = widget.onSaveKey;
    var enteredKey = '';
    final locals = AppLocalizations.of(context)!;
    final form = GlobalKey<FormState>();
    final key = await showDialog<String>(
        context: context,
        animationStyle: AppMotion.dialogStyle(context),
        builder: (context) => AlertDialog(
              title: Text(locals.nerdVpnManualKey),
              content: Form(
                key: form,
                child: TextFormField(
                  onChanged: (value) => enteredKey = value,
                  autofocus: true,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  maxLength: 37,
                  decoration: const InputDecoration(hintText: 'nvpn_…'),
                  validator: (value) => NerdVpnAccess.isValidKey(value ?? '')
                      ? null
                      : locals.nerdVpnKeyInvalid,
                ),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(locals.cancel)),
                TextButton(
                    onPressed: () {
                      if (form.currentState!.validate()) {
                        Navigator.of(context).pop(enteredKey.trim());
                      }
                    },
                    child: Text(locals.ok)),
              ],
            ));
    if (key != null && mounted && widget.account == account) {
      await _run(() async {
        await saveKey(key);
        return true;
      });
    }
  }

  String _description(NerdVpnAccessStatus status, AppLocalizations locals) {
    switch (status.state) {
      case 'ready':
        return locals.nerdVpnAccessReady;
      case 'waiting':
        final date = status.availableAt;
        return date == null
            ? locals.nerdVpnAccessWaitingUnknown
            : locals.nerdVpnAccessWaiting(_date(date));
      case 'disabled':
        return locals.nerdVpnAccessDisabled;
      case 'denied':
        return locals.nerdVpnAccessDenied;
      case 'proxyRequired':
        return locals.nerdVpnProxyRequired;
      case 'rateLimited':
        return locals.instanceRateLimitedHelp;
      case 'unavailable':
        return locals.nerdVpnAccessUnavailable;
      default:
        return isNerdVpnOnionUrl(widget.account.url)
            ? locals.nerdVpnOnionSetup
            : locals.nerdVpnAccessSignIn;
    }
  }

  String _date(DateTime value) =>
      DateFormat.yMMMd(Localizations.localeOf(context).toLanguageTag())
          .add_jm()
          .format(value.toLocal());

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final busy = _busy || widget.authenticating;
    final signedIn = hasHistoryAccount(widget.account);
    return Shortcuts(
      shortcuts: {
        LogicalKeySet(LogicalKeyboardKey.select): const ActivateIntent(),
      },
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: FutureBuilder<NerdVpnAccessStatus>(
          future: _status,
          builder: (context, snapshot) {
            final status = snapshot.data;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                    status?.state == 'waiting'
                        ? locals.nerdVpnApprovalPending
                        : locals.nerdVpnAccessTitle,
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                if (snapshot.hasError || _failed)
                  Text(locals.accountActionFailed),
                if (_probeFailure case final result?)
                  Text([
                    if (!result.checking) locals.nerdVpnNewKeyCheckFailed,
                    instanceConnectionProbeMessage(locals, result.failure),
                  ].join('\n')),
                if (_checkLimit?.state == 'rateLimited' &&
                    status?.state != 'rateLimited')
                  Text(locals.instanceRateLimitedHelp),
                if (_checkLimit?.retryAt case final deadline?
                    when deadline != status?.retryAt)
                  Text(locals.nerdVpnAccessRetryAt(_date(deadline))),
                if (!snapshot.hasError && status != null && !_savedCheckFailed)
                  Text(_description(status, locals)),
                if (_keyVerified && status?.ready == true)
                  Text(locals.nerdVpnKeyVerified),
                if (status?.retryAt != null)
                  Text(locals.nerdVpnAccessRetryAt(_date(status!.retryAt!))),
                if (widget.onSignIn case final signIn?) ...[
                  const SizedBox(height: 12),
                  if (signedIn)
                    Text(locals.loggedIn,
                        style: Theme.of(context).textTheme.titleSmall),
                  Text(signedIn
                      ? locals.nerdVpnSignedInHelp
                      : locals.nerdVpnAccountSignInHelp),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: busy ? null : signIn,
                    icon: const Icon(Icons.login),
                    label: Text(locals.nerdVpnAccountSignIn),
                  ),
                ],
                if (busy || snapshot.connectionState == ConnectionState.waiting)
                  const LinearProgressIndicator(),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => _run(widget.onCheck, checking: true),
                      child: Text(status?.state == 'waiting'
                          ? locals.nerdVpnCheckEligibility
                          : locals.nerdVpnCheckAccess),
                    ),
                    TextButton(
                        onPressed: busy ? null : _preferences,
                        child: Text(locals.nerdVpnPreferences)),
                    TextButton(
                        onPressed: busy ? null : _enterKey,
                        child: Text(locals.nerdVpnManualKey)),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => AutoRouter.of(context).push(isTv
                              ? const TvSettingsManageServersRoute()
                              : const ManageServersRoute()),
                      child: Text(locals.chooseInstance),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
