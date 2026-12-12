import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/subscription_management/states/subscribe_button.dart';
import 'package:clipious/utils/motion.dart';
import 'package:clipious/utils/views/tv/components/tv_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../notifications/views/components/bell_icon.dart';
import 'subscription_options.dart';

class SubscribeButton extends StatelessWidget {
  final String channelId;
  final String? channelName;
  final String subCount;
  final bool watchStyle;

  const SubscribeButton({
    super.key,
    required this.channelId,
    this.channelName,
    required this.subCount,
    this.watchStyle = false,
  });

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: SubscriptionControl(
              channelId: channelId,
              channelName: channelName,
              subCount: subCount,
              watchStyle: watchStyle,
            ),
          ),
          if (channelId.trim().isNotEmpty)
            BellIcon(itemId: channelId, type: BellIconType.channel),
        ],
      );
}

/// Shares destination labels, account scoping and activation across devices.
class SubscriptionControl extends StatefulWidget {
  final String channelId;
  final String? channelName;
  final String subCount;
  final bool watchStyle;
  final bool tv;
  final bool? autofocus;
  final ValueChanged<bool>? onFocusChanged;

  const SubscriptionControl({
    super.key,
    required this.channelId,
    this.channelName,
    required this.subCount,
    this.watchStyle = false,
    this.tv = false,
    this.autofocus,
    this.onFocusChanged,
  });

  @override
  State<SubscriptionControl> createState() => _SubscriptionControlState();
}

class _SubscriptionControlState extends State<SubscriptionControl> {
  @override
  Widget build(BuildContext context) {
    final channelId = widget.channelId;
    if (channelId.trim().isEmpty) return const SizedBox.shrink();
    final session = context.select((AppCubit? app) => (
          profile: app?.state.profileId,
          revision: app?.state.sessionRevision,
          changing: app?.state.globalLoading == true ||
              app?.state.sessionRecoveryRequired == true,
        ));
    final profile = db.profileId;
    final inactive = session.changing ||
        (session.profile != null && session.profile != profile);
    return BlocProvider(
      key: ValueKey((channelId, profile, session.revision)),
      create: (_) => SubscribeButtonCubit(SubscribeButtonState.init(channelId)),
      child: BlocBuilder<SubscribeButtonCubit, SubscribeButtonState>(
        builder: (context, state) {
          final locals = AppLocalizations.of(context)!;
          final colors = Theme.of(context).colorScheme;
          final deviceFollowing =
              state.localStatus == SubscriptionStatus.ready &&
                  state.isOfflineSubscribed;
          final accountFollowing =
              state.accountStatus == SubscriptionStatus.ready &&
                  state.isAccountSubscribed;
          final label = switch ((deviceFollowing, accountFollowing)) {
            (true, true) => locals.subscribedOnBoth,
            (true, false) => locals.subscribedOnDevice,
            (false, true) => locals.subscribedInAccount,
            _ when state.localStatus == SubscriptionStatus.checking =>
              locals.checkingSubscription,
            _
                when state.localStatus == SubscriptionStatus.unavailable ||
                    state.accountStatus == SubscriptionStatus.unavailable ||
                    state.accountStatus == SubscriptionStatus.checking =>
              locals.subscriptionOptions,
            _ => locals.subscribe,
          };
          final progress = state.localBusy ||
              state.accountBusy ||
              state.localStatus == SubscriptionStatus.checking;
          final count = widget.subCount.trim();
          final content = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (progress)
                SizedBox.square(
                  dimension: 18,
                  child: MotionLoadingIndicator(
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      semanticsLabel: state.localBusy || state.accountBusy
                          ? locals.updatingSubscription
                          : null,
                    ),
                  ),
                )
              else
                Icon(state.isSubscribed ? Icons.done : Icons.add, size: 18),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  count.isEmpty ? label : '$label · $count',
                  semanticsLabel: count.isEmpty ? label : '$label, $count',
                  maxLines: widget.tv ? 2 : null,
                  overflow: widget.tv ? TextOverflow.ellipsis : null,
                ),
              ),
            ],
          );
          final available = !inactive &&
              (state.accountStatus != SubscriptionStatus.signedOut ||
                  state.localStatus == SubscriptionStatus.unavailable ||
                  state.canChangeOffline);
          void activate() => activateSubscription(context, state,
              tv: widget.tv, channelName: () => widget.channelName);
          if (widget.tv) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: TvButton(
                autofocus: widget.autofocus,
                onFocusChanged: widget.onFocusChanged,
                unfocusedColor: colors.surface.withValues(alpha: 0),
                onPressed: available ? (_) => activate() : null,
                builder: (context, focused) => Semantics(
                  button: true,
                  enabled: available,
                  focused: focused,
                  onTap: available ? activate : null,
                  liveRegion: progress,
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
                    child: content,
                  ),
                ),
              ),
            );
          }

          return FilledButton.tonal(
            style: widget.watchStyle
                ? FilledButton.styleFrom(
                    backgroundColor: colors.surfaceContainerHighest,
                    foregroundColor: colors.onSurface,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  )
                : null,
            onPressed: available ? activate : null,
            child: Semantics(liveRegion: progress, child: content),
          );
        },
      ),
    );
  }
}
