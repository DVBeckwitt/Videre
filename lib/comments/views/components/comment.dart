import 'package:auto_route/auto_route.dart';
import 'package:clipious/comments/states/single_comment.dart';
import 'package:clipious/comments/views/components/comments.dart';
import 'package:clipious/router.dart';
import 'package:clipious/utils/views/components/text_linkified.dart';
import 'package:clipious/utils/views/components/channel_avatar.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/video_thumbnail.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';

import '../../../player/states/player.dart';
import '../../../utils/models/image_object.dart';
import '../../models/comment.dart';

class SingleCommentView extends StatelessWidget {
  final Comment comment;
  final Video video;
  final Widget? timestampButton;
  final VoidCallback? onOpenReplies;

  const SingleCommentView(
      {super.key,
      required this.comment,
      required this.video,
      this.timestampButton,
      this.onOpenReplies});

  void openChannel(BuildContext context, String authorId) {
    AutoRouter.of(context).push(ChannelRoute(channelId: authorId));
  }

  @override
  Widget build(BuildContext context) {
    var player = context.read<PlayerCubit>();
    var locals = AppLocalizations.of(context)!;
    ColorScheme colors = Theme.of(context).colorScheme;

    return BlocProvider(
      create: (context) =>
          SingleCommentCubit(SingleCommentState(comment: comment)),
      child: BlocBuilder<SingleCommentCubit, SingleCommentState>(
        builder: (context, state) {
          var cubit = context.read<SingleCommentCubit>();
          return Padding(
            padding: const EdgeInsets.all(8.0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  onTap: () => openChannel(context, state.comment.authorId),
                  child: Padding(
                    padding: const EdgeInsets.all(8.0),
                    child: WatchArtworkScope(
                      video: video,
                      child: ChannelAvatar(
                        name: state.comment.author,
                        images: state.comment.authorThumbnails,
                        size: 20,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      InkWell(
                        onTap: () =>
                            openChannel(context, state.comment.authorId),
                        child: Text(
                          state.comment.author,
                          style: TextStyle(color: colors.secondary),
                        ),
                      ),
                      Row(
                        children: [
                          Visibility(
                            visible: state.comment.creatorHeart != null,
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(vertical: 8.0),
                              child: Container(
                                decoration: BoxDecoration(
                                    color: colors.primaryContainer,
                                    borderRadius: BorderRadius.circular(20)),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 4.0, horizontal: 8),
                                  child: Row(
                                    children: [
                                      const Icon(
                                        Icons.favorite,
                                        color: Colors.red,
                                        size: 15,
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8.0),
                                        child: WatchArtworkScope(
                                          video: video,
                                          child: ChannelAvatar(
                                            name: state.comment.creatorHeart
                                                    ?.creatorName ??
                                                '',
                                            images: [
                                              ImageObject(
                                                  null,
                                                  state.comment.creatorHeart
                                                          ?.creatorThumbnail ??
                                                      '',
                                                  0,
                                                  0),
                                            ],
                                            size: 15,
                                          ),
                                        ),
                                      ),
                                      Text(state.comment.creatorHeart
                                              ?.creatorName ??
                                          '')
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (timestampButton case final button?) button,
                      TextLinkified(
                        text: state.comment.content,
                        video: video,
                        player: timestampButton == null ? player : null,
                      ),
                      Row(
                        children: [
                          Visibility(
                              visible: state.comment.likeCount > 0,
                              child: Padding(
                                padding: const EdgeInsets.only(right: 4.0),
                                child: Icon(Icons.thumb_up,
                                    size: 15, color: colors.secondary),
                              )),
                          Visibility(
                              visible: state.comment.likeCount > 0,
                              child: Text(state.comment.likeCount.toString())),
                          Expanded(
                              child: Text(
                            state.comment.publishedText,
                            textAlign: TextAlign.end,
                            style: TextStyle(color: colors.secondary),
                          )),
                        ],
                      ),
                      Visibility(
                          visible: state.comment.replies != null,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 4.0),
                            child: FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(
                                  minimumSize: const Size(0, 48)),
                              onPressed: () {
                                if (!state.showingChildren) {
                                  onOpenReplies?.call();
                                }
                                cubit.toggleShowChildren();
                              },
                              icon: Icon(state.showingChildren
                                  ? Icons.expand_less
                                  : Icons.expand_more),
                              label: Text(locals.nReplies(
                                  state.comment.replies?.replyCount ?? 0)),
                            ),
                          )),
                      Visibility(
                          visible: state.showingChildren,
                          child: CommentsView(
                            key: ValueKey(
                                'children-of-${state.comment.commentId}'),
                            video: video,
                            continuation: state.comment.replies?.continuation,
                          ))
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
