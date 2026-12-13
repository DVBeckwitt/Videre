import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../utils/states/item_list.dart';
import 'public_feed_status.dart';

class EmptySubscriptionFeed extends StatelessWidget {
  final VoidCallback onRefresh;
  final bool autofocus;
  final ItemListErrors error;

  const EmptySubscriptionFeed(
      {super.key,
      required this.onRefresh,
      this.autofocus = false,
      this.error = ItemListErrors.none});

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(
            error == ItemListErrors.none
                ? locals.nVideos(0)
                : PublicFeedStatus.namedFeedMessage(
                    locals, locals.subscriptions, error),
            textAlign: TextAlign.center),
        const SizedBox(height: 4),
        FilledButton.tonal(
            autofocus: autofocus,
            onPressed: onRefresh,
            child: Text(
                error == ItemListErrors.none ? locals.refresh : locals.retry)),
      ]),
    );
  }
}
