import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/globals.dart' show db;
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/views/components/saved_account_setting.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/views/components/simple_list_item.dart';
import 'package:clipious/utils/views/components/top_loading.dart';

import '../../services/subscription_account.dart';
import '../../states/manage_subscriptions.dart';

@RoutePage()
class ManageSubscriptionsScreen extends StatelessWidget {
  const ManageSubscriptionsScreen({super.key});

  Future<void> _changeSubscription(Future<void> change) async {
    try {
      await change;
    } catch (_) {
      // The cubit exposes failures in the screen's error and retry controls.
    }
  }

  void _confirmUnsubscribe(
      BuildContext context, ManageSubscriptionCubit cubit, String channelId,
      {required bool onDevice}) {
    final locals = AppLocalizations.of(context)!;
    final database = db;
    final profile = database.profileId;
    final selection = onDevice ? null : SubscriptionAccount.currentSelection;
    okCancelDialog(
        context, locals.unSubscribeQuestion, locals.youCanSubscribeAgainLater,
        () {
      if (!identical(db, database) || db.profileId != profile) return;
      if (onDevice) {
        _changeSubscription(cubit.unsubscribeOffline(channelId));
      } else if (selection == SubscriptionAccount.currentSelection) {
        _changeSubscription(cubit.unsubscribe(channelId));
      }
    });
  }

  Widget _subscriptionsTab(BuildContext context, ManageSubscriptionsState state,
      {required bool onDevice}) {
    final cubit = context.read<ManageSubscriptionCubit>();
    final count = onDevice ? state.offlineSubs.length : state.subs.length;
    if (!state.loading && count == 0) {
      return Center(
          child: onDevice || !state.hasError
              ? Text(AppLocalizations.of(context)!.noChannels)
              : null);
    }
    return Stack(children: [
      RefreshIndicator(
          onRefresh: cubit.refreshSubs,
          child: ListView.builder(
            itemCount: count,
            itemBuilder: (context, index) {
              final (id, name) = onDevice
                  ? (
                      state.offlineSubs[index].channelId,
                      state.offlineSubs[index].channelName
                    )
                  : (state.subs[index].authorId, state.subs[index].author);
              return GestureDetector(
                onTap: () => AutoRouter.of(context)
                    .push(ChannelRoute(channelId: id))
                    .then((_) => cubit.refreshSubs()),
                child: SimpleListItem(
                    key: ValueKey(id),
                    index: index,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(child: Text(name)),
                        IconButton.filledTonal(
                          visualDensity: VisualDensity.compact,
                          onPressed: () => _confirmUnsubscribe(
                              context, cubit, id,
                              onDevice: onDevice),
                          icon: const Icon(Icons.clear, size: 15),
                        )
                      ],
                    )),
              );
            },
          )),
      if (state.loading) const TopListLoading(),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(title: Text(locals.manageSubscriptions)),
      body: SafeArea(
        child: Center(
          child: Container(
            alignment: Alignment.topCenter,
            constraints: BoxConstraints(maxWidth: tabletMaxVideoWidth),
            child: BlocProvider(
              create: (context) =>
                  ManageSubscriptionCubit(const ManageSubscriptionsState()),
              child: BlocBuilder<ManageSubscriptionCubit,
                  ManageSubscriptionsState>(builder: _tabs),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tabs(BuildContext context, ManageSubscriptionsState state) {
    final locals = AppLocalizations.of(context)!;
    final cubit = context.read<ManageSubscriptionCubit>();
    return DefaultTabController(
      length: state.isLoggedIn ? 2 : 1,
      child: Column(
        children: [
          SavedAccountSetting(
            title: locals.subscriptionAccount,
            defaultLabel: locals.subscriptionAccountDefault,
            unavailableLabel: locals.subscriptionAccountUnavailable,
            help: locals.subscriptionAccountHelp,
            icon: Icons.subscriptions_outlined,
            revision: SubscriptionAccount.revision,
            preference: SubscriptionAccount.preference,
            choices: SubscriptionAccount.choices,
            save: SubscriptionAccount.save,
          ),
          TabBar(tabs: [
            if (state.isLoggedIn)
              Tab(
                text: locals.invidiousAccount,
              ),
            Tab(text: locals.onDeviceSubscriptions),
          ]),
          if (state.hasError)
            Padding(
              padding: const EdgeInsets.all(8.0),
              child: Row(
                children: [
                  Expanded(child: Text(locals.itemlistErrorGeneric)),
                  TextButton.icon(
                    onPressed: cubit.refreshSubs,
                    icon: const Icon(Icons.refresh),
                    label: Text(locals.retry),
                  ),
                ],
              ),
            ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(8.0),
              child: TabBarView(
                children: [
                  if (state.isLoggedIn)
                    _subscriptionsTab(context, state, onDevice: false),
                  _subscriptionsTab(context, state, onDevice: true),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
