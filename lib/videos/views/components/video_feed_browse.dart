import 'package:flutter/foundation.dart' show mergeSort;
import 'package:flutter/material.dart';

import '../../../content_filter/community_filter.dart';
import '../../../podcasts/views/routed_podcast_episodes.dart';
import '../../../utils/models/paginated_list.dart';
import '../../models/video.dart';
import '../../models/ided_video.dart';
import 'community_browse.dart';

/// RSS entries have their own playback actions. Keep them out of the YouTube
/// pagination, channel filters and video metadata.
class VideoFeedBrowse<T> extends StatelessWidget {
  final PaginatedList<T> source;
  final List<T> items;
  final bool remoteFailed;
  final List<CommunityMatch> Function(T item)? match;
  final Widget Function(BuildContext, VideoBrowseItems<T>, Widget?) builder;

  const VideoFeedBrowse({
    super.key,
    required this.source,
    required this.items,
    required this.remoteFailed,
    required this.match,
    required this.builder,
  });

  List<T> get _browseItems {
    if (source is! ContinuationList && source is! PageBasedPaginatedList) {
      return items;
    }
    // An upload can move across a channel or search page boundary between
    // requests. Keep one card/key while retaining the server's raw page size.
    final ids = <String>{};
    return [
      for (final item in items)
        if (item is! Video || ids.add(item.videoId)) item,
    ];
  }

  @override
  Widget build(BuildContext context) => CommunityBrowse<T>(
        items: _browseItems,
        match: match,
        builder: (context, visible, notice) {
          final feed = source is SubscriptionVideoList
              ? source as SubscriptionVideoList
              : null;
          // RSS publishers do not belong to user-defined YouTube channel
          // groups. Include them in All and Ungrouped.
          if (feed == null ||
              feed.isNamedGroup ||
              feed.channelFilter?.value?.exclude == false) {
            return builder(context, VideoBrowseItems<T>._(visible), notice);
          }
          return RoutedPodcastEpisodes(
            video: true,
            builder: (context, episodes) {
              if (episodes.isEmpty) {
                return builder(context, VideoBrowseItems<T>._(visible), notice);
              }
              return _RssVideoPage<T>(
                key: ValueKey(episodes.first.profileId),
                visible: visible,
                episodes: episodes,
                pageSize: feed.maxResults,
                // A failed fetch must never strand the rest of the RSS archive.
                remoteFrontier: feed.getHasMore() && !remoteFailed
                    ? _oldestPublication(items)
                    : null,
                builder: (rows) => builder(context, rows, notice),
              );
            },
          );
        },
      );
}

int? _published(Object? entry) => switch (entry) {
      Video(:final published?) => published * 1000,
      PodcastFeedEntry(:final episode) =>
        episode.publishedAt?.millisecondsSinceEpoch,
      _ => null,
    };

int? _oldestPublication(Iterable<Object?> items) {
  int? oldest;
  for (final item in items) {
    final date = _published(item);
    if (date != null && (oldest == null || date < oldest)) oldest = date;
  }
  return oldest;
}

bool _atOrAfter(Object? entry, int? boundary) {
  if (boundary == null) return true;
  final date = _published(entry);
  return date != null && date >= boundary;
}

class _RssVideoPage<T> extends StatefulWidget {
  final List<T> visible;
  final List<PodcastFeedEntry> episodes;
  final int pageSize;
  final int? remoteFrontier;
  final Widget Function(VideoBrowseItems<T> rows) builder;

  const _RssVideoPage(
      {super.key,
      required this.visible,
      required this.episodes,
      required this.pageSize,
      required this.remoteFrontier,
      required this.builder});

  @override
  State<_RssVideoPage<T>> createState() => _RssVideoPageState<T>();
}

class _RssVideoPageState<T> extends State<_RssVideoPage<T>> {
  late int _episodeLimit = widget.pageSize;

  @override
  Widget build(BuildContext context) {
    // Each source exposes its known time interval. Avoid inserting the next
    // remote page above an already visible archive of older RSS episodes.
    final frontier = widget.remoteFrontier;
    bool withinRemotePage(PodcastFeedEntry entry) =>
        _atOrAfter(entry, frontier);
    final local =
        widget.episodes.take(_episodeLimit).takeWhile(withinRemotePage);
    final hasLocalPage = widget.episodes.length > _episodeLimit &&
        withinRemotePage(widget.episodes[_episodeLimit]);
    final nextEpisode =
        hasLocalPage ? _published(widget.episodes[_episodeLimit]) : null;
    final merged = <Object?>[
      for (final video in widget.visible)
        if (_atOrAfter(video, nextEpisode)) video,
      ...local,
    ];
    // Keep the original order for timestamps shared by several uploads.
    mergeSort(merged, compare: (a, b) {
      final left = _published(a), right = _published(b);
      if (left == null) return right == null ? 0 : 1;
      return right == null ? -1 : right.compareTo(left);
    });
    return widget.builder(VideoBrowseItems<T>._(merged,
        showMoreEpisodes: hasLocalPage
            ? () => setState(() => _episodeLimit += widget.pageSize)
            : null));
  }
}

class VideoBrowseItems<T> {
  final List<Object?> _items;
  final VoidCallback? showMoreEpisodes;
  const VideoBrowseItems._(this._items, {this.showMoreEpisodes});

  int get length => _items.length;
  bool get isEmpty => _items.isEmpty;

  Key keyAt(int index) => switch (_items[index]) {
        PodcastFeedEntry(:final episode) => ValueKey(('rss', episode.id)),
        IdedVideo(:final videoId) => ValueKey(('video', videoId)),
        final item => ObjectKey(item),
      };

  Widget build(int index, Widget Function(T item) buildVideo,
      {bool compact = false, bool autofocus = false, double? episodeWidth}) {
    final item = _items[index];
    if (item is PodcastFeedEntry) {
      final tile = PodcastFeedEpisodeTile(
          key: ValueKey('rss-video-${item.episode.id}'),
          entry: item,
          compact: compact,
          autofocus: autofocus);
      return episodeWidth == null
          ? tile
          : SizedBox(width: episodeWidth, child: tile);
    }
    return buildVideo(item as T);
  }
}
