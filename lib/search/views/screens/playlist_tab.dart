import 'package:auto_route/annotations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/views/components/playlist_list.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/search/states/search.dart';
import 'package:clipious/search/views/screens/search.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/models/paginated_list.dart';

@RoutePage()
class SearchPlaylistTab extends StatelessWidget {
  const SearchPlaylistTab({super.key});

  @override
  Widget build(BuildContext context) {
    return Builder(builder: (context) {
      final query = context.select((SearchCubit s) => s.submittedQuery);
      final country = context.select((SettingsCubit s) => s.state.country.code);
      final sortBy = context.select((SearchCubit s) => s.state.filters.sortBy);
      final date = context.select((SearchCubit s) => s.state.filters.date);
      final duration =
          context.select((SearchCubit s) => s.state.filters.duration);

      return FractionallySizedBox(
        child: PlaylistList(
            key: ValueKey((query, sortBy, date, duration, country)),
            paginatedList: PageBasedPaginatedList<Playlist>.onDemand(
              getPage: (page) => service
                  .search(query,
                      enrichResults: false,
                      page: page,
                      sortBy: sortBy,
                      type: SearchType.playlist,
                      date: date,
                      duration: duration)
                  .then((value) => value.pageOf(value.playlists)),
              maxResults: searchPageSize,
            ),
            canDeleteVideos: false),
      );
    });
  }
}
