import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:clipious/channels/models/channel.dart';
import 'package:clipious/router.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/search/views/screens/search.dart';
import 'package:clipious/utils/views/components/paginated_list_view.dart';
import 'package:clipious/videos/views/components/community_browse.dart';

import '../components/search_channel_hero_card.dart';

@RoutePage()
class SearchChannelTab extends StatelessWidget {
  const SearchChannelTab({super.key});

  @override
  Widget build(BuildContext context) {
    return buildSearchTab(
        context,
        SearchType.channel,
        (result) => result.channels,
        (pages) => PaginatedListView<Channel>(
            communityMatch: channelCommunityMatches,
            paginatedList: pages,
            itemBuilder: (channel) => SearchChannelHeroCard(
                  key: ValueKey(channel.authorId),
                  channel: channel,
                  onOpen: () => context.router
                      .push(ChannelRoute(channelId: channel.authorId)),
                )));
  }
}
