import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/comments/states/comments.dart';
import 'package:clipious/comments/states/comments_container.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/comments/models/video_comments.dart';
import 'package:clipious/player/views/components/minimize_on_swipe_down.dart';
import 'package:clipious/player/states/player.dart';

import 'comments.dart';
import 'timed_comments.dart';

/// Supplies the dismissal action of the enclosing Watch sheet or side pane.
class CommentsPanelDismissal extends InheritedWidget {
  final VoidCallback onDismiss;

  const CommentsPanelDismissal({
    super.key,
    required this.onDismiss,
    required super.child,
  });

  static VoidCallback? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<CommentsPanelDismissal>()
      ?.onDismiss;

  @override
  bool updateShouldNotify(CommentsPanelDismissal oldWidget) =>
      onDismiss != oldWidget.onDismiss;
}

class CommentsContainer extends StatelessWidget {
  final Video video;
  final VideoComments? topPage;
  final CommentsCubit? topPreview;
  final ValueChanged<VideoComments>? onTopPageLoaded;
  final bool watchStyle;
  final bool followPlayingSource;

  const CommentsContainer({
    super.key,
    required this.video,
    this.topPage,
    this.topPreview,
    this.onTopPageLoaded,
    this.watchStyle = false,
    this.followPlayingSource = false,
  });

  @override
  Widget build(BuildContext context) {
    final originalKey = CommentsCubit.sourceKey(video);
    final currentKey = followPlayingSource
        ? context.select((PlayerCubit player) {
            final playing = player.state.currentlyPlaying;
            return playing?.videoId == video.videoId
                ? CommentsCubit.sourceKey(playing!)
                : originalKey;
          })
        : originalKey;
    final sameSource = currentKey == originalKey;
    final sourceVideo = sameSource
        ? video
        : context.read<PlayerCubit>().state.currentlyPlaying!;
    final initialPage = sameSource ? topPage : null;
    return BlocProvider(
      key: ValueKey(video.videoId),
      create: (context) =>
          CommentsContainerCubit(const CommentsContainerState()),
      child: BlocBuilder<CommentsContainerCubit, CommentsContainerState>(
        builder: (context, state) {
          final locals = AppLocalizations.of(context)!;
          final cubit = context.read<CommentsContainerCubit>();
          final theme = Theme.of(context);
          if (watchStyle) {
            final dismiss = CommentsPanelDismissal.maybeOf(context);
            final physics =
                dismiss != null ? const AlwaysScrollableScrollPhysics() : null;
            final list = state.sortBy == 'timed'
                ? TimedCommentsView(scrollPhysics: physics)
                : CommentsList.scrollable(
                    key: ValueKey(state.sortBy), physics: physics);
            return BlocProvider(
              key: ValueKey((state.source, currentKey)),
              create: (_) => CommentsCubit.forVideo(
                sourceVideo,
                source: state.source,
                sortBy: 'top',
                topPreview: sameSource ? topPreview : null,
                initialPage: initialPage?.videoId == null ||
                        initialPage?.videoId == sourceVideo.videoId
                    ? initialPage
                    : null,
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(locals.comments, style: theme.textTheme.titleLarge),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final (sort, label) in [
                          ('top', locals.topSorting),
                          ('new', locals.newSorting),
                          ('timed', locals.timedCommentsSorting),
                        ])
                          ChoiceChip(
                            label: Text(label),
                            selected: state.sortBy == sort,
                            onSelected: (_) => cubit.changeSorting(sort),
                          ),
                      ],
                    ),
                    Expanded(
                      child: BlocListener<CommentsCubit, CommentsState>(
                        listenWhen: (_, next) =>
                            !next.loadingComments && next.error.isEmpty,
                        listener: (_, next) {
                          if (sameSource) onTopPageLoaded?.call(next.comments);
                        },
                        child: Builder(builder: (context) {
                          final top = context.read<CommentsCubit>();
                          final visible = state.sortBy == 'new'
                              ? list
                              : BlocProvider.value(value: top, child: list);
                          return BlocProvider(
                            create: (_) => CommentsCubit.forVideo(sourceVideo,
                                source: state.source, sortBy: 'new'),
                            child: dismiss == null
                                ? visible
                                : MinimizeOnSwipeDown.scrollablePanel(
                                    key: ValueKey(state.sortBy),
                                    onSwipeDown: dismiss,
                                    child: visible,
                                  ),
                          );
                        }),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      locals.comments,
                      style: theme.textTheme.titleMedium
                          ?.copyWith(color: theme.colorScheme.secondary),
                    ),
                  ),
                  DropdownButton<String>(
                    value: state.sortBy,
                    onChanged: cubit.changeSorting,
                    items: [
                      DropdownMenuItem(
                        value: 'top',
                        child: Text(locals.topSorting),
                      ),
                      DropdownMenuItem(
                        value: 'new',
                        child: Text(locals.newSorting),
                      ),
                    ],
                  )
                ],
              ),
              CommentsView(
                key: ValueKey('comments-${state.sortBy}-${state.source}'),
                video: sourceVideo,
                source: state.source,
                sortBy: state.sortBy,
                initialPage: state.sortBy == 'top' ? initialPage : null,
              ),
            ],
          );
        },
      ),
    );
  }
}
