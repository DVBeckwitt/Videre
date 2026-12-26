import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/views/tv/components/tv_horizontal_item_list.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/video_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

class PublicVideoShelf extends StatelessWidget {
  const PublicVideoShelf(this.feed,
      {super.key, required this.small, required this.nestedScroll})
      : onItemFocus = null;

  const PublicVideoShelf.tv(this.feed,
      {super.key, required void Function(Video, int, bool) this.onItemFocus})
      : small = true,
        nestedScroll = false;

  final PublicVideoFeed feed;
  final bool small;
  final bool nestedScroll;
  final void Function(Video, int, bool)? onItemFocus;

  @override
  Widget build(BuildContext context) {
    // The list owns its request and rows. Replace both on a region change.
    final country = feed == PublicVideoFeed.trending
        ? context
            .select((SettingsCubit settings) => settings.state.country.code)
        : null;
    final key = ValueKey((feed, country));
    final source = PublicVideoFeedList(feed);
    if (onItemFocus != null) {
      return ColoredBox(
        color: Theme.of(context).colorScheme.surface,
        child: TvHorizontalVideoList(
          key: key,
          onItemFocus: onItemFocus,
          paginatedVideoList: source,
        ),
      );
    }
    return VideoList(
      key: key,
      nestedScroll: nestedScroll,
      scrollDirection: small ? Axis.horizontal : Axis.vertical,
      small: small,
      animateDownload: true,
      communityBrowse: true,
      paginatedVideoList: source,
    );
  }
}
