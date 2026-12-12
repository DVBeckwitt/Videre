import 'package:auto_route/auto_route.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/playback_instance_control.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/views/components/text_linkified.dart';
import 'package:clipious/utils/views/components/channel_avatar.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/video_metrics.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';

import '../../../subscription_management/view/components/subscribe_button.dart';
import 'community_browse.dart';
import 'video_dislike_metrics.dart';
import 'video_thumbnail.dart';

class VideoInfo extends StatelessWidget {
  final Video video;
  final int? dislikes;
  final int? estimatedLikes;
  final bool loadDislikes;
  final bool activePlayback;
  final bool titleAndChannelInfo, descriptionAndTags;

  const VideoInfo(
      {super.key,
      required this.video,
      this.dislikes,
      this.estimatedLikes,
      this.loadDislikes = false,
      this.activePlayback = false,
      this.titleAndChannelInfo = true,
      this.descriptionAndTags = true});

  void openChannel(BuildContext context) {
    final channelId = video.authorId;
    if (channelId == null || channelId.isEmpty) return;
    AutoRouter.of(context).push(ChannelRoute(channelId: channelId));
  }

  void showSearchWindow(BuildContext context, String query) {
    AutoRouter.of(context).push(SearchRoute(
      query: query,
      searchNow: true,
    ));
  }

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    ColorScheme colorScheme = Theme.of(context).colorScheme;
    var textTheme = Theme.of(context).textTheme;
    var player = context.read<PlayerCubit>();
    final useDislikes = context
        .select((SettingsCubit cubit) => cubit.state.useReturnYoutubeDislike);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (titleAndChannelInfo)
            VideoChannelCommunityLabels(
              authorId: video.authorId,
              authorUrl: video.authorUrl,
            ),
          if (titleAndChannelInfo)
            SelectableText(
              video.title ?? '',
              style: textTheme.titleLarge?.copyWith(
                  color: colorScheme.onSurface, fontWeight: FontWeight.w700),
              textAlign: TextAlign.start,
            ),
          if (titleAndChannelInfo)
            Padding(
              padding: const EdgeInsets.only(bottom: 8.0),
              child: loadDislikes
                  ? VideoDislikeMetrics(
                      video: video,
                      style: textTheme.bodyMedium,
                    )
                  : VideoMetrics(
                      video: video,
                      dislikes: useDislikes ? dislikes : null,
                      estimatedLikes: useDislikes ? estimatedLikes : null,
                      style: textTheme.bodyMedium,
                      iconSize: 15,
                    ),
            ),
          if (titleAndChannelInfo)
            Container(
              margin: const EdgeInsets.symmetric(vertical: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      InkWell(
                        onTap: () => openChannel(context),
                        borderRadius: BorderRadius.circular(20),
                        child: WatchArtworkScope(
                          video: video,
                          child: ChannelAvatar(
                            name: video.author ?? '',
                            images: video.authorThumbnails,
                            size: 40,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: InkWell(
                          onTap: () => openChannel(context),
                          child: SelectableText(video.author ?? '',
                              style: textTheme.titleSmall,
                              onTap: () => openChannel(context)),
                        ),
                      ),
                      if (video.authorId?.isNotEmpty == true)
                        const Icon(Icons.chevron_right_rounded),
                    ]),
                    if (video.authorId?.isNotEmpty == true) ...[
                      const SizedBox(height: 12),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: SubscribeButton(
                          channelId: video.authorId!,
                          channelName: video.author,
                          subCount: video.subCountText ?? '',
                        ),
                      ),
                    ],
                  ]),
            ),
          if (titleAndChannelInfo)
            if (activePlayback)
              const PlaybackInstanceButton(
                key: ValueKey('watch-instance-quick'),
              )
            else
              WatchDetailsInstanceButton(video: video),
          if (descriptionAndTags)
            TextLinkified(
              text: video.displayDescription,
              video: video,
              player: player,
            ),
          if (descriptionAndTags) const Divider(),
          if (descriptionAndTags)
            Wrap(
              spacing: 4,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Padding(
                  padding: EdgeInsets.only(right: 4.0),
                  child: Icon(
                    Icons.remove_red_eye,
                    size: 15,
                  ),
                ),
                Text((video.isListed ?? true)
                    ? locals.videoListed
                    : locals.videoUnlisted),
                Visibility(
                  visible: video.isFamilyFriendly ?? true,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4.0),
                    child: Icon(
                      Icons.child_care,
                      size: 15,
                    ),
                  ),
                ),
                Visibility(
                    visible: video.isFamilyFriendly ?? true,
                    child: Text(locals.videoIsFamilyFriendly))
              ],
            ),
          if (descriptionAndTags)
            Padding(
              padding: const EdgeInsets.only(top: 8.0),
              child: Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  children: video.keywords
                      .map((e) => InkWell(
                            onTap: () => showSearchWindow(context, e),
                            child: Container(
                              decoration: BoxDecoration(
                                  color: colorScheme.secondaryContainer,
                                  borderRadius: BorderRadius.circular(20)),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8.0, vertical: 4),
                                child: Text(e),
                              ),
                            ),
                          ))
                      .toList(growable: true)
                    ..insert(
                        0,
                        InkWell(
                          onTap: () =>
                              showSearchWindow(context, video.genre ?? ''),
                          child: Container(
                            decoration: BoxDecoration(
                                color: colorScheme.secondaryContainer,
                                borderRadius: BorderRadius.circular(20)),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8.0, vertical: 4),
                              child: Text(video.genre ?? ''),
                            ),
                          ),
                        ))),
            )
        ],
      ),
    );
  }
}
