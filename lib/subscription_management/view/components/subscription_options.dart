import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../services/subscription_account.dart';
import '../../states/subscribe_button.dart';

void activateSubscription(BuildContext context, SubscribeButtonState presented,
    {required bool tv, required String? Function() channelName}) {
  if (!context.mounted) return;
  final cubit = context.read<SubscribeButtonCubit>();
  final database = db;
  final selection = SubscriptionAccount.currentSelection;
  final session = context.read<AppCubit?>()?.state.sessionRevision;
  final locals = AppLocalizations.of(context)!;

  bool ownerCurrent() {
    if (!context.mounted ||
        cubit.isClosed ||
        !identical(db, database) ||
        db.profileId != selection.profile) {
      return false;
    }
    final app = context.read<AppCubit?>()?.state;
    return app?.sessionRevision == session &&
        app?.globalLoading != true &&
        app?.sessionRecoveryRequired != true;
  }

  if (!ownerCurrent() || ModalRoute.of(context)?.isCurrent == false) return;
  final state = cubit.state;
  if (presented.accountStatus == SubscriptionStatus.signedOut &&
      presented.localStatus != SubscriptionStatus.unavailable) {
    if (!presented.canChangeOffline ||
        state.accountStatus != SubscriptionStatus.signedOut) {
      return;
    }
    final target = !presented.isOfflineSubscribed;
    final messenger = ScaffoldMessenger.maybeOf(context);
    Future<void> changeDevice() async {
      if (!ownerCurrent() ||
          !cubit.state.canChangeOffline ||
          cubit.state.isOfflineSubscribed == target) {
        return;
      }
      try {
        await cubit.setOfflineSubscription(target, channelName: channelName());
      } catch (_) {
        if (ownerCurrent() && messenger != null && messenger.mounted) {
          messenger.showSnackBar(SnackBar(
            content: Text(locals.deviceSubscriptionChangeFailed),
            // TV retries by selecting the same focused button.
            action: tv
                ? null
                : SnackBarAction(label: locals.retry, onPressed: changeDevice),
          ));
        }
      }
    }

    changeDevice();
    return;
  }

  Widget buildOptions() => BlocProvider.value(
        value: cubit,
        child: _SubscriptionOptions(
          ownerCurrent: ownerCurrent,
          accountCurrent: () =>
              ownerCurrent() &&
              SubscriptionAccount.currentSelection == selection,
          channelName: channelName,
        ),
      );

  if (tv) {
    showDialog<void>(
      context: context,
      animationStyle: AppMotion.dialogStyle(context),
      builder: (context) => Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.accept): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.open): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        },
        child: AlertDialog(
          scrollable: true,
          title: Text(locals.manageSubscriptions),
          content: SizedBox(width: 420, child: buildOptions()),
          actions: [
            TextButton(
              autofocus: !state.canChangeOffline &&
                  state.localStatus != SubscriptionStatus.unavailable,
              onPressed: () => Navigator.of(context).pop(),
              child: Text(locals.remoteClose),
            ),
          ],
        ),
      ),
    );
  } else {
    showSafeModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(locals.manageSubscriptions,
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 16),
              buildOptions(),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(locals.remoteClose),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SubscriptionOptions extends StatefulWidget {
  const _SubscriptionOptions({
    required this.ownerCurrent,
    required this.accountCurrent,
    required this.channelName,
  });

  final bool Function() ownerCurrent;
  final bool Function() accountCurrent;
  final String? Function() channelName;

  @override
  State<_SubscriptionOptions> createState() => _SubscriptionOptionsState();
}

class _SubscriptionOptionsState extends State<_SubscriptionOptions> {
  final _deviceFocus = FocusNode();
  final _accountFocus = FocusNode();
  final _bothFocus = FocusNode();
  bool _deviceChangeFailed = false;
  bool _accountChangeFailed = false;
  bool _addingBoth = false;

  @override
  void dispose() {
    _deviceFocus.dispose();
    _accountFocus.dispose();
    _bothFocus.dispose();
    super.dispose();
  }

  Future<void> _changeDevice(bool subscribed) async {
    if (!widget.ownerCurrent()) return;
    final cubit = context.read<SubscribeButtonCubit>();
    if (!cubit.state.canChangeOffline ||
        cubit.state.isOfflineSubscribed == subscribed) {
      return;
    }
    if (_deviceChangeFailed) setState(() => _deviceChangeFailed = false);
    try {
      await cubit.setOfflineSubscription(subscribed,
          channelName: widget.channelName());
    } catch (_) {
      if (mounted && widget.ownerCurrent()) {
        setState(() => _deviceChangeFailed = true);
      }
    }
  }

  Future<void> _changeAccount(bool subscribed) async {
    if (!widget.accountCurrent()) return;
    final cubit = context.read<SubscribeButtonCubit>();
    if (!cubit.state.canChangeAccount ||
        cubit.state.isAccountSubscribed == subscribed) {
      return;
    }
    if (_accountChangeFailed) setState(() => _accountChangeFailed = false);
    try {
      await cubit.setAccountSubscription(subscribed);
    } catch (_) {
      if (mounted && widget.accountCurrent()) {
        setState(() => _accountChangeFailed = true);
      }
    }
  }

  bool _canAddBoth(SubscribeButtonState state) =>
      state.canChangeOffline &&
      state.canChangeAccount &&
      !state.isOfflineSubscribed &&
      !state.isAccountSubscribed;

  Future<void> _addBoth() async {
    final cubit = context.read<SubscribeButtonCubit>();
    if (_addingBoth || !widget.accountCurrent() || !_canAddBoth(cubit.state)) {
      return;
    }
    setState(() => _addingBoth = true);
    await Future.wait([_changeDevice(true), _changeAccount(true)]);
    if (!mounted) return;
    if (_bothFocus.hasFocus && !_canAddBoth(cubit.state)) {
      final focus = _accountChangeFailed ? _accountFocus : _deviceFocus;
      focus.requestFocus();
    }
    setState(() => _addingBoth = false);
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final cubit = context.read<SubscribeButtonCubit>();
    return ListenableBuilder(
      listenable: SubscriptionAccount.revision,
      builder: (context, _) =>
          BlocBuilder<SubscribeButtonCubit, SubscribeButtonState>(
        builder: (context, state) {
          if (!widget.ownerCurrent()) {
            return Text(locals.subscriptionOptionsChanged);
          }
          final accountCurrent = widget.accountCurrent();
          final deviceRetry =
              state.localStatus == SubscriptionStatus.unavailable;
          final accountRetry =
              state.accountStatus == SubscriptionStatus.unavailable;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SubscriptionDestination(
                title: locals.onDevice,
                status: _deviceChangeFailed
                    ? locals.deviceSubscriptionChangeFailed
                    : _status(locals, state.localStatus,
                        state.isOfflineSubscribed, state.localBusy),
                busy: state.localBusy,
                actionLabel: deviceRetry ||
                        _deviceChangeFailed ||
                        state.localStatus == SubscriptionStatus.checking
                    ? locals.retry
                    : state.isOfflineSubscribed
                        ? locals.unsubscribeOnDevice
                        : locals.subscribeOnDevice,
                focusNode: _deviceFocus,
                autofocus: true,
                onPressed: deviceRetry ||
                        (state.localStatus == SubscriptionStatus.checking &&
                            _deviceFocus.hasFocus)
                    ? () {
                        if (widget.ownerCurrent() &&
                            cubit.state.localStatus ==
                                SubscriptionStatus.unavailable) {
                          cubit.retryLocalStatus();
                        }
                      }
                    : state.localStatus == SubscriptionStatus.ready
                        ? () => _changeDevice(!state.isOfflineSubscribed)
                        : null,
              ),
              if (!accountCurrent ||
                  state.accountStatus != SubscriptionStatus.signedOut) ...[
                const Divider(),
                _SubscriptionDestination(
                  title: locals.invidiousAccount,
                  status: !accountCurrent
                      ? locals.subscriptionOptionsChanged
                      : accountRetry && _accountChangeFailed
                          ? locals.accountSubscriptionChangeFailed
                          : _status(locals, state.accountStatus,
                              state.isAccountSubscribed, state.accountBusy),
                  busy: accountCurrent && state.accountBusy,
                  actionLabel: accountRetry ||
                          state.accountStatus == SubscriptionStatus.checking
                      ? locals.retry
                      : state.isAccountSubscribed
                          ? locals.unsubscribeInAccount
                          : locals.subscribeInAccount,
                  focusNode: _accountFocus,
                  onPressed: !accountCurrent
                      ? null
                      : accountRetry ||
                              (state.accountStatus ==
                                      SubscriptionStatus.checking &&
                                  _accountFocus.hasFocus)
                          ? () {
                              if (widget.accountCurrent() &&
                                  cubit.state.accountStatus ==
                                      SubscriptionStatus.unavailable) {
                                cubit.retryAccountStatus();
                              }
                            }
                          : state.accountStatus == SubscriptionStatus.ready
                              ? () => _changeAccount(!state.isAccountSubscribed)
                              : null,
                ),
              ],
              if (_addingBoth || (accountCurrent && _canAddBoth(state)))
                TextButton(
                  focusNode: _bothFocus,
                  onPressed: _addBoth,
                  child: Text(locals.subscribeToBoth),
                ),
            ],
          );
        },
      ),
    );
  }

  String _status(AppLocalizations locals, SubscriptionStatus status,
      bool subscribed, bool busy) {
    if (busy) return locals.updatingSubscription;
    return switch (status) {
      SubscriptionStatus.checking => locals.checkingSubscription,
      SubscriptionStatus.unavailable => locals.checkingSubscriptionFailed,
      SubscriptionStatus.ready =>
        subscribed ? locals.subscribed : locals.notSubscribed,
      SubscriptionStatus.signedOut => locals.notSubscribed,
    };
  }
}

class _SubscriptionDestination extends StatelessWidget {
  const _SubscriptionDestination({
    required this.title,
    required this.status,
    required this.busy,
    required this.actionLabel,
    required this.focusNode,
    this.autofocus = false,
    this.onPressed,
  });

  final String title;
  final String status;
  final bool busy;
  final String actionLabel;
  final FocusNode focusNode;
  final bool autofocus;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Semantics(
            liveRegion: true,
            child: Row(children: [
              if (busy) ...[
                const SizedBox.square(
                  dimension: 14,
                  child: MotionLoadingIndicator(
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Flexible(child: Text(status)),
            ]),
          ),
          if (onPressed != null)
            TextButton(
              autofocus: autofocus,
              focusNode: focusNode,
              onPressed: onPressed,
              child: Text(actionLabel),
            )
          else
            const SizedBox(height: 8),
        ],
      );
}
