import 'package:clipious/videos/models/ided_video.dart';
import 'package:clipious/videos/models/community_video_filter.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/globals.dart' show innerHorizontalPadding;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/states/item_list.dart';
import 'package:clipious/utils/views/components/placeholders.dart';
import 'package:clipious/utils/views/components/top_loading.dart';
import 'package:clipious/videos/views/components/video_in_list.dart';

import '../../../downloads/models/downloaded_video.dart';
import '../../../home/views/components/active_tab_refresh.dart';
import '../../../utils/models/paginated_list.dart';
import 'video_feed_browse.dart';
import 'feed_video_branding.dart';
import 'empty_subscription_feed.dart';
import '../../../subscription_management/view/components/subscription_group_page_action.dart';
import 'compact_video.dart';
import 'public_feed_status.dart';

const smallVideoAspectRatio = 0.76;
const smallVideoViewHeight = 140.0;

double smallVideoListHeight(BuildContext context) {
  final label = Theme.of(context).textTheme.labelSmall;
  final fontSize = label?.fontSize ?? 11;
  final extra = MediaQuery.textScalerOf(context).scale(fontSize) - fontSize;
  // Each compact card has a title and author beneath its fixed-size artwork.
  return smallVideoViewHeight +
      (extra > 0 ? (2 * extra * (label?.height ?? 1.45)).ceilToDouble() : 0);
}

class VideoList<T extends IdedVideo> extends StatelessWidget {
  final PaginatedList<T> paginatedVideoList;
  final String? tags;
  final bool animateDownload;
  final Axis scrollDirection;
  final bool small;
  final bool showMetrics;
  final bool allowModalSheet;
  final bool communityBrowse;
  final bool publicRecordingSource;
  final bool nestedScroll;
  final VideoCardLayout layout;
  final bool showChannel;
  final Function(BuildContext context, Video video)? showVideoModalSheet;
  final Function(BuildContext context, Video video)? openVideoOverride;

  const VideoList(
      {super.key,
      required this.paginatedVideoList,
      this.tags,
      this.animateDownload = false,
      this.scrollDirection = Axis.vertical,
      this.showMetrics = true,
      this.allowModalSheet = true,
      this.communityBrowse = false,
      this.publicRecordingSource = false,
      this.nestedScroll = false,
      this.layout = VideoCardLayout.standard,
      this.showChannel = true,
      this.showVideoModalSheet,
      this.openVideoOverride,
      this.small = false});

  @override
  Widget build(BuildContext context) {
    ColorScheme colorScheme = Theme.of(context).colorScheme;
    var locals = AppLocalizations.of(context)!;
    var textTheme = Theme.of(context).textTheme;
    return BlocProvider(
      create: (context) =>
          ItemListCubit<T>(ItemListState<T>(itemList: paginatedVideoList)),
      child: BlocConsumer<ItemListCubit<T>, ItemListState<T>>(
        listenWhen: (previous, next) =>
            previous.loading &&
            !next.loading &&
            next.error != ItemListErrors.none &&
            next.items.isNotEmpty &&
            next.itemList is PublicVideoFeedList,
        listener: (context, state) {
          if (!TickerMode.of(context)) return;
          if (state.itemList case PublicVideoFeedList(:final feed)) {
            final cubit = context.read<ItemListCubit<T>>();
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
              content:
                  Text(PublicFeedStatus.message(locals, feed, state.error)),
              action: SnackBarAction(
                  label: locals.retry, onPressed: cubit.retryItems),
            ));
          }
        },
        builder: (context, state) {
          var cubit = context.read<ItemListCubit<T>>();
          final subscriptionFeed = state.itemList is SubscriptionVideoList;
          final namedFeed = state.itemList is SubscriptionVideoList &&
                  (state.itemList as SubscriptionVideoList).isNamedGroup
              ? state.itemList as SubscriptionVideoList
              : null;
          List<T> items = state.items;
          if (items.isNotEmpty && items[0] is Video) {
            items = filteredVideos(state.items.cast()).cast<T>();
          }

          final gridCount = small || layout == VideoCardLayout.flowRow
              ? 1
              : getGridCount(context);
          final gap = small ? 8.0 : 5.0;
          final refresh =
              state.itemList.hasRefresh() ? cubit.refreshItems : null;
          final browse = VideoFeedBrowse<T>(
            source: state.itemList,
            items: items,
            remoteFailed: state.error != ItemListErrors.none,
            match: communityBrowse
                ? (item) =>
                    item is Video ? videoCommunityMatches(item) : const []
                : null,
            builder: (context, items, hiddenNotice) {
              Widget buildRows(VoidCallback Function(VoidCallback) trackPage) {
                if (state.itemList case PublicVideoFeedList(:final feed)
                    when !state.loading &&
                        state.items.isEmpty &&
                        hiddenNotice == null) {
                  return PublicFeedStatus(
                      feed: feed,
                      error: state.error,
                      onRetry: cubit.refreshItems);
                }
                final moreEpisodes = items.showMoreEpisodes;
                final failed = state.error != ItemListErrors.none;
                final canLoadMore =
                    moreEpisodes != null || state.itemList.getHasMore();
                if (subscriptionFeed &&
                    namedFeed == null &&
                    items.isEmpty &&
                    !state.loading &&
                    (failed || !canLoadMore) &&
                    hiddenNotice == null) {
                  return EmptySubscriptionFeed(
                      error: state.error,
                      onRefresh:
                          failed ? cubit.retryItems : cubit.refreshItems);
                }
                return NotificationListener<ScrollNotification>(
                  onNotification: (notice) {
                    if (nestedScroll &&
                        notice.depth == 0 &&
                        notice is ScrollUpdateNotification) {
                      cubit.onScrollEvent(notice.metrics);
                    }
                    return false;
                  },
                  child: Stack(
                    alignment: Alignment.topCenter,
                    children: [
                      if (!small && state.loading) const TopListLoading(),
                      namedFeed == null &&
                              state.error != ItemListErrors.none &&
                              items.isEmpty &&
                              hiddenNotice == null
                          ? Container(
                              alignment: Alignment.center,
                              color: colorScheme.surface,
                              child: InkWell(
                                  onTap: cubit.retryItems,
                                  child: Text(
                                    state.error ==
                                            ItemListErrors
                                                .nerdVpnApprovalPending
                                        ? locals.nerdVpnAccessPendingShort
                                        : locals.couldntFetchVideos,
                                    style: small
                                        ? textTheme.labelSmall
                                        : textTheme.bodyMedium,
                                  )),
                            )
                          : namedFeed == null &&
                                  items.isEmpty &&
                                  !state.loading &&
                                  hiddenNotice == null
                              ? FilledButton.tonal(
                                  onPressed: canLoadMore
                                      ? cubit.getMoreItems
                                      : cubit.refreshItems,
                                  child: Text(canLoadMore
                                      ? locals.loadMore
                                      : locals.refresh))
                              : Padding(
                                  padding:
                                      EdgeInsets.only(top: small ? 0.0 : 4.0),
                                  child: RefreshIndicator(
                                    onRefresh: () async {
                                      if (!small) await refresh?.call();
                                    },
                                    child: LayoutBuilder(
                                        builder: (context, constraints) {
                                      final cardWidth = (constraints.maxWidth -
                                              gap * (gridCount - 1)) /
                                          gridCount;
                                      final scale =
                                          MediaQuery.textScalerOf(context);
                                      final extent = switch (layout) {
                                        VideoCardLayout.flowRow =>
                                          compactVideoRowHeight(context) +
                                              innerHorizontalPadding,
                                        VideoCardLayout.flowFeed =>
                                          cardWidth * 9 / 16 +
                                              scale.scale(16) * 2.45 +
                                              scale.scale(12) * 1.5 +
                                              32,
                                        _ => small &&
                                                scrollDirection ==
                                                    Axis.horizontal
                                            ? smallVideoViewHeight /
                                                smallVideoAspectRatio
                                            : null,
                                      };
                                      final noticeCount =
                                          hiddenNotice == null ? 0 : 1;
                                      final trailing = <Widget>[
                                        if ((moreEpisodes != null ||
                                                canLoadMore && !failed) &&
                                            !state.loading)
                                          Center(
                                              child: TextButton.icon(
                                                  onPressed: moreEpisodes ??
                                                      cubit.getMoreItems,
                                                  icon: const Icon(
                                                      Icons.expand_more),
                                                  label:
                                                      Text(locals.loadMore))),
                                        if (failed && !state.loading)
                                          Center(
                                              child: TextButton.icon(
                                                  onPressed: cubit.retryItems,
                                                  icon:
                                                      const Icon(Icons.refresh),
                                                  label: Text(locals.retry))),
                                      ];
                                      final itemIndices = {
                                        for (var i = 0; i < items.length; i++)
                                          items.keyAt(i): i + noticeCount
                                      };
                                      final delegate =
                                          SliverGridDelegateWithFixedCrossAxisCount(
                                        crossAxisCount: gridCount,
                                        crossAxisSpacing: gap,
                                        mainAxisSpacing: gap,
                                        mainAxisExtent: extent,
                                        childAspectRatio: small
                                            ? smallVideoAspectRatio
                                            : getGridAspectRatio(context),
                                      );
                                      Widget buildItem(
                                          BuildContext context, int index) {
                                        if (noticeCount != 0 && index == 0) {
                                          return Center(child: hiddenNotice);
                                        }
                                        index -= noticeCount;
                                        if (index < items.length) {
                                          return KeyedSubtree(
                                              key: items.keyAt(index),
                                              child: items.build(index, (v) {
                                                Widget card(Video? display) =>
                                                    VideoListItem(
                                                      small: small,
                                                      showMetrics: showMetrics,
                                                      key: ValueKey(
                                                          '${v.videoId}-${small.toString()}'),
                                                      video: display,
                                                      publicRecordingSource:
                                                          publicRecordingSource ||
                                                              state.itemList
                                                                  is PublicVideoFeedList,
                                                      offlineVideo:
                                                          v is DownloadedVideo
                                                              ? v
                                                              : null,
                                                      animateDownload:
                                                          animateDownload,
                                                      showVideoModalSheet:
                                                          showVideoModalSheet,
                                                      allowModalSheet:
                                                          allowModalSheet,
                                                      openVideoOverride:
                                                          openVideoOverride,
                                                      showCommunityLabels:
                                                          communityBrowse,
                                                      layout: layout,
                                                      showChannel: showChannel,
                                                    );
                                                return v is Video
                                                    ? feedVideoCard(
                                                        state.itemList, v, card,
                                                        publicRecordingSource:
                                                            publicRecordingSource)
                                                    : card(null);
                                              }, compact: small));
                                        }
                                        final action = index - items.length;
                                        if (action < trailing.length) {
                                          return trailing[action];
                                        }
                                        return VideoListItemPlaceHolder(
                                            small: small);
                                      }

                                      if (namedFeed != null) {
                                        return CustomScrollView(
                                          controller: nestedScroll
                                              ? null
                                              : cubit.scrollController,
                                          primary: nestedScroll ? true : null,
                                          physics:
                                              const AlwaysScrollableScrollPhysics(),
                                          slivers: [
                                            SliverGrid(
                                                delegate:
                                                    SliverChildBuilderDelegate(
                                                        buildItem,
                                                        childCount:
                                                            noticeCount +
                                                                items.length,
                                                        findChildIndexCallback:
                                                            (key) =>
                                                                itemIndices[
                                                                    key]),
                                                gridDelegate: delegate),
                                            SliverToBoxAdapter(
                                                child:
                                                    SubscriptionGroupPageAction(
                                                        feed: namedFeed,
                                                        loading: state.loading,
                                                        isEmpty: items.isEmpty,
                                                        hidden: hiddenNotice !=
                                                                null ||
                                                            items.length <
                                                                state.items
                                                                    .length,
                                                        error: state.error,
                                                        load: trackPage(
                                                            cubit.getMoreItems),
                                                        retry: trackPage(
                                                            cubit.retryItems))),
                                          ],
                                        );
                                      }
                                      return GridView.builder(
                                        findChildIndexCallback: (key) =>
                                            itemIndices[key],
                                        physics: !small &&
                                                (subscriptionFeed ||
                                                    state.itemList
                                                        is PublicVideoFeedList)
                                            ? const AlwaysScrollableScrollPhysics()
                                            : null,
                                        controller: nestedScroll
                                            ? null
                                            : cubit.scrollController,
                                        primary: nestedScroll ? true : null,
                                        scrollDirection: scrollDirection,
                                        gridDelegate: delegate,
                                        itemCount: noticeCount +
                                            items.length +
                                            trailing.length +
                                            (state.loading ? 5 * gridCount : 0),
                                        itemBuilder: buildItem,
                                      );
                                    }),
                                  ),
                                )
                    ],
                  ),
                );
              }

              return namedFeed == null
                  ? buildRows((action) => action)
                  : SubscriptionGroupPageProgress(
                      loading: state.loading,
                      visibleCount: items.length,
                      canLoad: namedFeed.getHasMore(),
                      failed: state.error != ItemListErrors.none ||
                          namedFeed.groupAccountFailed ||
                          namedFeed.groupFailedChannelCount > 0,
                      builder: (_, __, track) => buildRows(track));
            },
          );
          return ActiveTabRefresh(
            scrollController: !nestedScroll && scrollDirection == Axis.vertical
                ? cubit.scrollController
                : null,
            onRefresh: refresh,
            child: browse,
          );
        },
      ),
    );
  }
}
