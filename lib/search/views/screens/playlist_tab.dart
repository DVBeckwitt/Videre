import 'package:auto_route/annotations.dart';
import 'package:flutter/material.dart';
import 'package:clipious/playlists/views/components/playlist_list.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/search/views/screens/search.dart';

@RoutePage()
class SearchPlaylistTab extends StatelessWidget {
  const SearchPlaylistTab({super.key});

  @override
  Widget build(BuildContext context) {
    final tab = watchSearchTab(
        context, SearchType.playlist, (result) => result.playlists);
    return FractionallySizedBox(
      child: PlaylistList(
          key: tab.key, paginatedList: tab.pages, canDeleteVideos: false),
    );
  }
}
