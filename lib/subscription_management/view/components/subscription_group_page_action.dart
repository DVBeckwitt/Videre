import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../utils/models/paginated_list.dart';
import '../../../utils/states/item_list.dart';
import '../../../videos/views/components/public_feed_status.dart';
import '../../../utils/views/tv/components/tv_button.dart';
import 'subscription_feed_groups.dart';

/// The explicit next-page control for a named subscription group's uploads.
class SubscriptionGroupPageAction extends StatelessWidget {
  final SubscriptionVideoList feed;
  final bool loading;
  final bool isEmpty;
  final bool hidden;
  final ItemListErrors error;
  final bool television;
  final bool autofocus;
  final VoidCallback load;
  final VoidCallback retry;

  const SubscriptionGroupPageAction(
      {super.key,
      required this.feed,
      required this.loading,
      required this.isEmpty,
      required this.hidden,
      required this.error,
      required this.load,
      required this.retry,
      this.television = false,
      this.autofocus = false});

  @override
  Widget build(BuildContext context) {
    final scope = SubscriptionGroupScope.maybeOf(context);
    if (scope == null) return const SizedBox.shrink();
    final locals = AppLocalizations.of(context)!;
    final name = scope.group.name;
    final count =
        feed.groupEligibleChannelCount ?? scope.group.channelIds.length;
    final partial = feed.groupFailedChannelCount;
    final stalled = feed.groupStalledChannelCount;
    final canLoad = feed.getHasMore();
    final failed = error != ItemListErrors.none;
    final retrying = failed || partial > 0 || feed.groupAccountFailed;
    final editing = count == 0 && !retrying;
    final notes = <String>[
      if (failed)
        PublicFeedStatus.namedFeedMessage(locals, locals.subscriptions, error),
      if (!failed && feed.groupAccountFailed)
        locals.subscriptionGroupAccountFailed,
      if (partial > 0) locals.subscriptionGroupFailedChannels(partial),
      if (stalled > 0) locals.subscriptionGroupStalledChannels(stalled),
      if (!loading && !canLoad && !retrying && stalled == 0 && !editing)
        if (hidden || feed.groupHadHiddenVideos)
          locals.subscriptionGroupHiddenVideos
        else
          locals.subscriptionGroupCaughtUp(name),
      if (canLoad && !retrying && !editing)
        locals.subscriptionGroupFromChannels(name, count),
    ];
    final String? label = loading
        ? locals.subscriptionGroupLoadingOlder
        : editing
            ? locals.subscriptionGroupEdit
            : retrying
                ? locals.retry
                : canLoad
                    ? isEmpty
                        ? locals.subscriptionGroupCheckVideos(name)
                        : locals.subscriptionGroupLoadOlder
                    : null;
    final VoidCallback? action = loading
        ? null
        : editing
            ? scope.edit
            : failed
                ? retry
                : canLoad
                    ? load
                    : null;
    final button = label == null
        ? null
        : television
            ? TvButton(
                autofocus: autofocus,
                onPressed: action == null ? null : (_) => action(),
                child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(label, textAlign: TextAlign.center)))
            : FilledButton.tonal(
                onPressed: action,
                child: Text(label, textAlign: TextAlign.center));
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment:
            television ? CrossAxisAlignment.center : CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (button != null) button,
          if (notes.isNotEmpty)
            Semantics(
                liveRegion: true,
                child: Text(notes.join('\n'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall)),
        ],
      ),
    );
  }
}

/// Track an explicit page request. State belongs to the current list cursor.
class SubscriptionGroupPageProgress extends StatefulWidget {
  final bool loading;
  final int visibleCount;
  final bool failed;
  final bool canLoad;
  final Widget Function(BuildContext context, int? focusIndex,
      VoidCallback Function(VoidCallback) onPage) builder;

  SubscriptionGroupPageProgress(
      {super.key,
      required ItemListState<Object?> state,
      required SubscriptionVideoList feed,
      required this.visibleCount,
      required this.builder})
      : loading = state.loading,
        failed = state.error != ItemListErrors.none || feed.hasGroupFailures,
        canLoad = feed.getHasMore();

  @override
  State<SubscriptionGroupPageProgress> createState() =>
      _SubscriptionGroupPageProgressState();
}

class _SubscriptionGroupPageProgressState
    extends State<SubscriptionGroupPageProgress> {
  int? _before;
  int? _focusIndex;

  @override
  void didUpdateWidget(SubscriptionGroupPageProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.loading && _before != null) {
      final before = _before!;
      _before = null;
      final count = widget.visibleCount - before;
      if (count > 0 || (!widget.failed && widget.canLoad)) {
        if (count > 0 && !widget.failed) _focusIndex = before;
        final locals = AppLocalizations.of(context)!;
        final message = count > 0
            ? locals.subscriptionGroupVideosAdded(count)
            : locals.subscriptionGroupNoNewVideos;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            final messenger = ScaffoldMessenger.maybeOf(context);
            messenger?.removeCurrentSnackBar();
            messenger?.showSnackBar(SnackBar(content: Text(message)));
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(
      context,
      _focusIndex,
      (action) => () {
            if (widget.loading) return;
            _before = widget.visibleCount;
            _focusIndex = null;
            action();
          });
}

/// A first-added TV card receives focus after an explicitly requested page.
class SubscriptionGroupAddedCard extends StatefulWidget {
  final Widget child;
  final bool focus;
  const SubscriptionGroupAddedCard(
      {super.key, required this.child, required this.focus});
  @override
  State<SubscriptionGroupAddedCard> createState() =>
      _SubscriptionGroupAddedCardState();
}

class _SubscriptionGroupAddedCardState
    extends State<SubscriptionGroupAddedCard> {
  final _node = FocusNode(skipTraversal: true, canRequestFocus: false);
  void _requestFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.focus) return;
      final target = _node.descendants
          .where((node) => node.canRequestFocus && !node.skipTraversal)
          .firstOrNull;
      target?.requestFocus();
    });
  }

  @override
  void initState() {
    super.initState();
    if (widget.focus) _requestFocus();
  }

  @override
  void didUpdateWidget(SubscriptionGroupAddedCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focus && !oldWidget.focus) _requestFocus();
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Focus(focusNode: _node, child: widget.child);
}
