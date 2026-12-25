import 'dart:async';

import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/channels/models/channel_videos.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/videos/views/components/video_in_list.dart';
import 'package:clipious/videos/views/components/video_list.dart';

import '../../../utils/models/paginated_list.dart';
import '../../models/channel.dart';
import '../../states/channel.dart';

class ChannelVideosView extends StatelessWidget {
  final Channel? channel;
  final Future<VideosWithContinuation> Function(
      String channelId, String? continuation) getVideos;

  const ChannelVideosView({super.key, this.channel, required this.getVideos});

  @override
  Widget build(BuildContext context) {
    final id =
        channel?.authorId ?? context.read<ChannelCubit>().state.tabChannelId;
    if (id == null) return const SizedBox.shrink();
    var colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: innerHorizontalPadding),
      child: Container(
        color: colorScheme.surface,
        child: VideoList(
          communityBrowse: true,
          publicRecordingSource: true,
          nestedScroll: true,
          // Flow's ChannelTabItems.kt uses the shared media card, omitting
          // the repeated creator identity inside its own channel page.
          layout: VideoCardLayout.flowFeed,
          showChannel: false,
          paginatedVideoList: ContinuationList<Video>(
              (continuation) => getVideos(id, continuation)),
          // tags: 'channel-video-list-${(key as ValueKey<String>).value}'
        ),
      ),
    );
  }
}
