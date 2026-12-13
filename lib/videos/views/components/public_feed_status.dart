import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../utils/models/paginated_list.dart';
import '../../../utils/states/item_list.dart';

class PublicFeedStatus extends StatelessWidget {
  final PublicVideoFeed feed;
  final ItemListErrors error;
  final VoidCallback onRetry;

  const PublicFeedStatus({
    super.key,
    required this.feed,
    required this.error,
    required this.onRetry,
  });

  static String message(
      AppLocalizations locals, PublicVideoFeed feed, ItemListErrors error) {
    final name =
        feed == PublicVideoFeed.popular ? locals.popular : locals.trending;
    return namedFeedMessage(locals, name, error);
  }

  static String namedFeedMessage(
      AppLocalizations locals, String name, ItemListErrors error) {
    return switch (error) {
      ItemListErrors.none => locals.publicFeedEmpty(name),
      ItemListErrors.invalidScope => locals.itemListErrorInvalidScope,
      ItemListErrors.feedDisabled => locals.publicFeedDisabled(name),
      ItemListErrors.feedAccessDenied => locals.publicFeedDenied(name),
      ItemListErrors.feedInvalid => locals.publicFeedInvalid(name),
      ItemListErrors.feedRateLimited => locals.instanceRateLimitedHelp,
      ItemListErrors.nerdVpnApprovalPending => locals.nerdVpnAccessPendingShort,
      _ => locals.publicFeedUnavailable(name),
    };
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return Center(
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          Text(message(locals, feed, error), textAlign: TextAlign.center),
          TextButton(
            onPressed: onRetry,
            child: Text(
                error == ItemListErrors.none ? locals.refresh : locals.retry),
          ),
        ],
      ),
    );
  }
}
