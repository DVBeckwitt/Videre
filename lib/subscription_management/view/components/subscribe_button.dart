import 'package:clipious/utils/motion.dart';
import 'package:clipious/utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/subscription_management/states/subscribe_button.dart';

import '../../../notifications/views/components/bell_icon.dart';
import '../../services/subscription_account.dart';

class SubscribeButton extends StatelessWidget {
  final String channelId;
  final String subCount;
  final bool watchStyle;

  const SubscribeButton(
      {super.key,
      required this.channelId,
      required this.subCount,
      this.watchStyle = false});

  static void showSubscriptionSheet(BuildContext context) {
    final cubit = context.read<SubscribeButtonCubit>();
    if (cubit.state.loading) return;
    final locals = AppLocalizations.of(context)!;

    if (cubit.state.isLoggedIn) {
      final selection = SubscriptionAccount.currentSelection;
      Future<void> apply(
          BuildContext sheet, Future<void> Function() change) async {
        if (context.mounted &&
            !cubit.isClosed &&
            selection == SubscriptionAccount.currentSelection) {
          await change();
        }
        if (sheet.mounted) Navigator.of(sheet).pop();
      }

      showSafeModalBottomSheet(
        context: context,
        builder: (context) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (cubit.state.isLoggedIn)
                TextButton(
                    onPressed: () => apply(
                        context, () => cubit.setAccountSubscription(true)),
                    child: Text(locals.invidiousAccount)),
              TextButton(
                  onPressed: () =>
                      apply(context, () => cubit.setOfflineSubscription(true)),
                  child: Text(locals.onDeviceSubscriptions)),
              if (cubit.state.isLoggedIn)
                TextButton(
                    onPressed: () => apply(context, () async {
                          await Future.wait([
                            cubit.setOfflineSubscription(true),
                            cubit.setAccountSubscription(true)
                          ]);
                        }),
                    child: Text(locals.both)),
            ],
          );
        },
      );
    } else {
      cubit.setOfflineSubscription(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        BlocProvider(
          create: (context) =>
              SubscribeButtonCubit(SubscribeButtonState.init(channelId)),
          child: BlocBuilder<SubscribeButtonCubit, SubscribeButtonState>(
            builder: (context, state) {
              var cubit = context.read<SubscribeButtonCubit>();
              final label =
                  state.isSubscribed ? locals.subscribed : locals.subscribe;
              return SizedBox(
                  height: watchStyle ? null : 25,
                  child: FilledButton.tonal(
                    style: watchStyle
                        ? FilledButton.styleFrom(
                            backgroundColor: Theme.of(context)
                                .colorScheme
                                .surfaceContainerHighest,
                            foregroundColor:
                                Theme.of(context).colorScheme.onSurface,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          )
                        : null,
                    onPressed: state.loading
                        ? null
                        : () {
                            if (state.isSubscribed) {
                              cubit.unsubscribe();
                            } else {
                              showSubscriptionSheet(context);
                            }
                          },
                    child: Row(
                      children: [
                        state.loading
                            ? const SizedBox(
                                width: 15,
                                height: 15,
                                child: MotionLoadingIndicator(
                                    child: CircularProgressIndicator(
                                  strokeWidth: 1,
                                )))
                            : Icon(state.isSubscribed ? Icons.done : Icons.add,
                                size: watchStyle ? 18 : 24),
                        Padding(
                          padding: const EdgeInsets.only(left: 8.0),
                          child: Text(
                              subCount.isEmpty ? label : '$label | $subCount'),
                        ),
                      ],
                    ),
                  ));
            },
          ),
        ),
        BellIcon(
          itemId: channelId,
          type: BellIconType.channel,
        )
      ],
    );
  }
}
