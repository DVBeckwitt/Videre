import 'package:auto_route/annotations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/search/states/search.dart';
import 'package:clipious/search/views/screens/search.dart';
import 'package:clipious/videos/views/components/video_list.dart';
import 'package:clipious/videos/views/components/video_in_list.dart';

@RoutePage()
class SearchVideoTab extends StatelessWidget {
  const SearchVideoTab({super.key});

  @override
  Widget build(BuildContext context) {
    return buildSearchTab(
        context,
        SearchType.video,
        (result) => result.videos,
        (pages) => ValueListenableBuilder<bool>(
              valueListenable: context.read<SearchCubit>().compactResults,
              builder: (context, compact, _) => VideoList(
                paginatedVideoList: pages,
                communityBrowse: true,
                publicRecordingSource: true,
                layout: compact
                    ? VideoCardLayout.flowRow
                    : VideoCardLayout.flowFeed,
              ),
            ));
  }
}
