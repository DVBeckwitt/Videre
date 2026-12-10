import 'package:clipious/utils/motion.dart';
import 'package:auto_route/annotations.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/subscription_management/view/components/subscription_feed_groups.dart';
import 'package:clipious/videos/models/community_video_filter.dart';
import 'package:clipious/videos/views/components/video_feed_browse.dart';
import 'package:clipious/videos/views/components/public_feed_status.dart';
import 'package:clipious/videos/views/components/video_thumbnail.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/views/components/placeholders.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';
import 'package:clipious/utils/views/tv/components/tv_button.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/videos/views/tv/components/video_item.dart';

import '../../../../utils/states/item_list.dart';

@RoutePage()
class TvGridScreen extends StatelessWidget {
  final PaginatedList<Video> paginatedVideoList;
  final String? tags;
  final String title;

  const TvGridScreen(
      {super.key,
      required this.paginatedVideoList,
      this.tags,
      required this.title});

  @override
  Widget build(BuildContext context) {
    if (paginatedVideoList is SubscriptionVideoList) {
      return SubscriptionFeedGroups(
        autofocus: true,
        builder: (context, feed, filters) => _buildGrid(context, feed, filters),
      );
    }
    return _buildGrid(context, paginatedVideoList, null);
  }

  Widget _buildGrid(
      BuildContext context, PaginatedList<Video> feed, Widget? filters) {
    var textTheme = Theme.of(context).textTheme;
    final focusFirstVideo = filters == null && feed is SubscriptionVideoList;
    return BlocProvider(
      create: (BuildContext context) =>
          ItemListCubit(ItemListState(itemList: feed)),
      child: Scaffold(
        body: TvOverscan(
          child: BlocBuilder<ItemListCubit<Video>, ItemListState<Video>>(
              builder: (context, state) {
            var cubit = context.read<ItemListCubit<Video>>();
            final items =
                state.items.where((video) => !video.filterHide).toList();
            final hasError = state.error != ItemListErrors.none;
            final showPageAction = state.itemList is SubscriptionVideoList &&
                (state.itemList.getHasMore() || hasError);
            final locals = AppLocalizations.of(context)!;
            return VideoFeedBrowse<Video>(
              source: feed,
              items: items,
              remoteFailed: hasError,
              match: videoCommunityMatches,
              builder: (context, items, hiddenNotice) => Column(children: [
                Row(
                  children: [
                    Text(
                      title,
                      style: textTheme.titleLarge,
                    ),
                    state.loading
                        ? const Padding(
                            padding: EdgeInsets.all(8.0),
                            child: SizedBox(
                                width: 15,
                                height: 15,
                                child: MotionLoadingIndicator(
                                    child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ))),
                          )
                        : const SizedBox.shrink()
                  ],
                ),
                if (filters != null) filters,
                if (feed is PublicVideoFeedList &&
                    !state.loading &&
                    state.items.isEmpty &&
                    hiddenNotice == null)
                  PublicFeedStatus(
                      feed: feed.feed,
                      error: state.error,
                      onRetry: cubit.refreshItems)
                else if (state.error == ItemListErrors.nerdVpnApprovalPending)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(locals.nerdVpnAccessPendingShort),
                  ),
                if (hiddenNotice != null) hiddenNotice,
                Expanded(
                    child: GridView(
                  controller: cubit.scrollController,
                  gridDelegate: TvVideoGridDelegate(context),
                  children: [
                    for (var i = 0; i < items.length; i++)
                      items.build(
                          i,
                          (e) => subscriptionVideoArtwork(
                              feed,
                              e,
                              TvVideoItem(
                                  key: ValueKey(e.videoId),
                                  video: e,
                                  autoFocus: focusFirstVideo && i == 0,
                                  showCommunityLabels: true)),
                          compact: true,
                          autofocus: focusFirstVideo && i == 0),
                    if (items.showMoreEpisodes != null || showPageAction)
                      Center(
                        // Keep remote focus on this action as Load more
                        // changes to Retry following a failed page request.
                        key: const ValueKey('subscription-page-action'),
                        child: TvButton(
                          autofocus: filters == null && items.isEmpty,
                          onPressed: state.loading
                              ? null
                              : (_) => (items.showMoreEpisodes ??
                                  (hasError
                                      ? cubit.retryItems
                                      : cubit.getMoreItems))(),
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(
                                items.showMoreEpisodes == null && hasError
                                    ? locals.retry
                                    : locals.loadMore),
                          ),
                        ),
                      ),
                    if (items.showMoreEpisodes != null &&
                        showPageAction &&
                        hasError)
                      Center(
                          key: const ValueKey('subscription-retry-action'),
                          child: TvButton(
                              autofocus: filters == null && items.isEmpty,
                              onPressed: state.loading
                                  ? null
                                  : (_) => cubit.retryItems(),
                              child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Text(locals.retry)))),
                    if (state.loading)
                      ...repeatWidget(() => const TvVideoItemPlaceHolder(),
                          count: 10)
                  ],
                ))
              ]),
            );
          }),
        ),
      ),
    );
  }
}
