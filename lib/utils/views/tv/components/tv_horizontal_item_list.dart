import 'package:clipious/content_filter/community_filter.dart';
import 'package:clipious/utils/motion.dart';
import 'package:clipious/videos/models/community_video_filter.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/video_feed_browse.dart';
import 'package:clipious/videos/views/components/public_feed_status.dart';
import 'package:clipious/videos/views/components/feed_video_branding.dart';
import 'package:clipious/videos/views/components/empty_subscription_feed.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/utils/states/item_list.dart';
import 'package:clipious/utils/views/components/placeholders.dart';
import 'package:clipious/videos/views/tv/components/video_item.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'tv_button.dart';
import '../../../../subscription_management/view/components/subscription_group_page_action.dart';

import '../../../../utils.dart';
import '../../../models/paginated_list.dart';

class TvHorizontalItemList<T> extends StatelessWidget {
  final PaginatedList<T> paginatedList;
  final Widget Function() getPlaceholder;
  final String? tags;
  final List<CommunityMatch> Function(T item)? communityMatch;
  final Widget Function(BuildContext context, int index, T item) buildItem;
  final int? autoFocusedIndex;

  const TvHorizontalItemList(
      {super.key,
      this.tags,
      this.communityMatch,
      this.autoFocusedIndex,
      required this.paginatedList,
      required this.buildItem,
      required this.getPlaceholder});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) =>
          ItemListCubit<T>(ItemListState<T>(itemList: paginatedList)),
      child: BlocBuilder<ItemListCubit<T>, ItemListState<T>>(
        builder: (context, state) {
          var cubit = context.read<ItemListCubit<T>>();
          final locals = AppLocalizations.of(context)!;
          // filter items if possible
          List<T> items = state.items;
          if (items.isNotEmpty && items[0] is Video) {
            items = filteredVideos(state.items.cast()).cast();
          }

          final hasLocallyHiddenVideos = items.length < state.items.length;
          return VideoFeedBrowse<T>(
            source: state.itemList,
            items: items,
            remoteFailed: state.error != ItemListErrors.none,
            match: communityMatch,
            builder: (context, items, hiddenNotice) {
              if (state.itemList case PublicVideoFeedList(:final feed)
                  when !state.loading &&
                      state.items.isEmpty &&
                      hiddenNotice == null) {
                return PublicFeedStatus(
                    feed: feed,
                    error: state.error,
                    onRetry: cubit.refreshItems);
              }
              final namedFeed = state.itemList is SubscriptionVideoList &&
                      (state.itemList as SubscriptionVideoList).isNamedGroup
                  ? state.itemList as SubscriptionVideoList
                  : null;
              Widget buildRows(int? focusedIndex,
                  VoidCallback Function(VoidCallback) trackPage) {
                final hasError = state.error != ItemListErrors.none;
                final moreEpisodes = items.showMoreEpisodes;
                final hasPaginationAction = hasError ||
                    moreEpisodes != null ||
                    state.itemList.getHasMore();
                final actions = <(String, VoidCallback)>[
                  if (moreEpisodes != null ||
                      (!hasError && hasPaginationAction))
                    (locals.loadMore, moreEpisodes ?? cubit.getMoreItems),
                  if (hasError) (locals.retry, cubit.retryItems),
                ];
                final noticeCount = hiddenNotice == null ? 0 : 1;
                if (namedFeed == null &&
                    state.itemList is SubscriptionVideoList &&
                    !state.loading &&
                    items.isEmpty &&
                    (hasError || !hasPaginationAction) &&
                    hiddenNotice == null) {
                  return EmptySubscriptionFeed(
                      error: state.error,
                      autofocus: hasError,
                      onRefresh:
                          hasError ? cubit.retryItems : cubit.refreshItems);
                }
                return Stack(
                  children: [
                    if (state.loading)
                      const MotionLoadingIndicator(
                          child: LinearProgressIndicator(
                        minHeight: 3,
                      )),
                    namedFeed == null &&
                            state.error ==
                                ItemListErrors.nerdVpnApprovalPending &&
                            items.isEmpty &&
                            hiddenNotice == null
                        ? Padding(
                            padding: const EdgeInsets.all(8),
                            child: FilledButton.tonal(
                                onPressed: cubit.retryItems,
                                child: Text(
                                    '${locals.nerdVpnAccessPendingShort} · ${locals.retry}')),
                          )
                        : namedFeed == null &&
                                !state.loading &&
                                items.isEmpty &&
                                !hasPaginationAction &&
                                hiddenNotice == null
                            ? const SizedBox.shrink()
                            : SizedBox(
                                height: 250,
                                child: ListView.builder(
                                  scrollDirection: Axis.horizontal,
                                  controller: cubit.scrollController,
                                  findChildIndexCallback: namedFeed == null
                                      ? null
                                      : (key) {
                                          if (key ==
                                              const ValueKey(
                                                  'group-page-action')) {
                                            return noticeCount + items.length;
                                          }
                                          for (var i = 0;
                                              i < items.length;
                                              i++) {
                                            if (items.keyAt(i) == key) {
                                              return noticeCount + i;
                                            }
                                          }
                                          return null;
                                        },
                                  itemCount: noticeCount +
                                      items.length +
                                      (namedFeed != null
                                          ? 1
                                          : state.loading
                                              ? 10
                                              : actions.length),
                                  itemBuilder: (context, index) {
                                    if (noticeCount != 0 && index == 0) {
                                      return SizedBox(
                                          width: 240,
                                          child: Center(child: hiddenNotice));
                                    }
                                    index -= noticeCount;
                                    if (namedFeed != null &&
                                        index >= items.length) {
                                      return SizedBox(
                                          key: const ValueKey(
                                              'group-page-action'),
                                          width: 240,
                                          child: Center(
                                              child: SubscriptionGroupPageAction(
                                                  feed: namedFeed,
                                                  isEmpty: items.isEmpty,
                                                  loading: state.loading,
                                                  hidden:
                                                      hasLocallyHiddenVideos ||
                                                          hiddenNotice != null,
                                                  error: state.error,
                                                  television: true,
                                                  autofocus: items.isEmpty,
                                                  load: trackPage(
                                                      cubit.getMoreItems),
                                                  retry: trackPage(
                                                      cubit.retryItems))));
                                    }
                                    if (!state.loading &&
                                        index >= items.length) {
                                      final (label, run) =
                                          actions[index - items.length];
                                      return SizedBox(
                                          width: 200,
                                          child: Center(
                                              child: TvButton(
                                                  autofocus: items.isEmpty &&
                                                      (state.itemList
                                                              is SubscriptionVideoList ||
                                                          hasLocallyHiddenVideos ||
                                                          hiddenNotice != null),
                                                  onPressed: (_) => run(),
                                                  child: Padding(
                                                      padding:
                                                          const EdgeInsets.all(
                                                              16),
                                                      child: Text(label)))));
                                    }
                                    if (index >= items.length) {
                                      return getPlaceholder();
                                    }
                                    final card = items.build(index,
                                        (e) => buildItem(context, index, e),
                                        compact: true,
                                        autofocus: index == autoFocusedIndex,
                                        episodeWidth: 240);
                                    return namedFeed == null
                                        ? card
                                        : SubscriptionGroupAddedCard(
                                            key: items.keyAt(index),
                                            focus: index == focusedIndex,
                                            child: card);
                                  },
                                ),
                              ),
                  ],
                );
              }

              return namedFeed == null
                  ? buildRows(null, (action) => action)
                  : SubscriptionGroupPageProgress(
                      loading: state.loading,
                      visibleCount: items.length,
                      canLoad: namedFeed.getHasMore(),
                      failed: state.error != ItemListErrors.none ||
                          namedFeed.groupAccountFailed ||
                          namedFeed.groupFailedChannelCount > 0,
                      builder: (_, index, track) => buildRows(index, track));
            },
          );
        },
      ),
    );
  }
}

class TvHorizontalVideoList extends StatelessWidget {
  final PaginatedList<Video> paginatedVideoList;
  final Function(BuildContext context, Video video)? onSelect;
  final String? tags;
  final int autoFocusedIndex;
  final bool communityBrowse;
  final bool publicRecordingSource;
  final void Function(Video video, int index, bool focus)? onItemFocus;

  const TvHorizontalVideoList(
      {super.key,
      this.tags,
      required this.paginatedVideoList,
      this.onSelect,
      this.communityBrowse = true,
      this.publicRecordingSource = false,
      this.autoFocusedIndex = 0,
      this.onItemFocus});

  @override
  Widget build(BuildContext context) {
    final namedGroup = paginatedVideoList is SubscriptionVideoList &&
        (paginatedVideoList as SubscriptionVideoList).isNamedGroup;
    return TvHorizontalItemList<Video>(
      autoFocusedIndex: namedGroup ? null : autoFocusedIndex,
      getPlaceholder: () => const TvVideoItemPlaceHolder(),
      paginatedList: paginatedVideoList,
      communityMatch: communityBrowse ? videoCommunityMatches : null,
      buildItem: (context, index, e) => feedVideoCard(
          paginatedVideoList,
          e,
          (display) => TvVideoItem(
                key: ValueKey('video-item-${e.videoId}'),
                video: display,
                showCommunityLabels: communityBrowse,
                publicRecordingSource: publicRecordingSource ||
                    paginatedVideoList is PublicVideoFeedList,
                autoFocus: !namedGroup && index == autoFocusedIndex,
                onSelect: onSelect,
                onFocusChange: onItemFocus != null
                    ? (focus) => onItemFocus!(e, index, focus)
                    : null,
              ),
          publicRecordingSource: publicRecordingSource),
    );
  }
}
