import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/notifications/models/db/channel_notifications.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/states/channel_notifications.dart';
import 'package:clipious/utils.dart';

class ChannelNotificationList extends StatelessWidget {
  const ChannelNotificationList({super.key});

  void deleteNotification(BuildContext context, ChannelNotification notif) {
    var cubit = context.read<ChannelNotificationListCubit>();
    var locals = AppLocalizations.of(context)!;
    okCancelDialog(
        context,
        locals.deleteChannelNotificationTitle,
        locals.deleteChannelNotificationContent,
        () => cubit.deleteNotification(notif));
  }

  @override
  Widget build(BuildContext context) => BlocProvider(
        create: (_) => ChannelNotificationListCubit([]),
        child: BlocBuilder<ChannelNotificationListCubit,
            List<ChannelNotification>>(
          builder: (context, channels) => notificationListRows(
            context,
            channels,
            id: (item) => item.channelId,
            title: (item) => item.channelName,
            open: (item) => AutoRouter.of(context)
                .push(ChannelRoute(channelId: item.channelId)),
            remove: (item) => deleteNotification(context, item),
          ),
        ),
      );
}

Widget notificationListRows<T>(
  BuildContext context,
  List<T> items, {
  required String Function(T) id,
  required String Function(T) title,
  required ValueChanged<T> open,
  required ValueChanged<T> remove,
}) {
  final colors = Theme.of(context).colorScheme;
  return ListView.builder(
    padding: const EdgeInsets.all(8),
    itemCount: items.length,
    itemBuilder: (context, index) {
      final item = items[index];
      return ListTile(
        key: ValueKey(id(item)),
        tileColor: index.isOdd
            ? colors.secondaryContainer.withValues(alpha: 0.5)
            : colors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10),
        title: Text(title(item), maxLines: 2, overflow: TextOverflow.ellipsis),
        onTap: () => open(item),
        trailing: IconButton(
          tooltip: AppLocalizations.of(context)!.delete,
          icon: const Icon(Icons.clear),
          onPressed: () => remove(item),
        ),
      );
    },
  );
}
