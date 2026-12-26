import 'package:clipious/comments/models/video_comments.dart';
import 'package:clipious/comments/states/comments.dart';
import 'package:clipious/comments/views/components/comment.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/utils/motion.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

class CommentsView extends StatefulWidget {
  final Video video;
  final String? continuation;
  final String? source;
  final String? sortBy;
  final VideoComments? initialPage;
  final CommentsList list;

  const CommentsView(
      {super.key,
      required this.video,
      this.continuation,
      this.source,
      this.sortBy,
      this.initialPage,
      this.list = const CommentsList()});

  @override
  State<CommentsView> createState() => _CommentsViewState();
}

class _CommentsViewState extends State<CommentsView>
    with AutomaticKeepAliveClientMixin {
  // An expanded reply thread owns its loaded pages until it is collapsed.
  @override
  bool get wantKeepAlive => widget.continuation != null;

  @override
  void didUpdateWidget(CommentsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.continuation != widget.continuation) updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return BlocProvider(
      key: ValueKey((
        CommentsCubit.sourceKey(widget.video),
        widget.continuation,
        widget.source,
        widget.sortBy
      )),
      create: (_) => CommentsCubit.forVideo(
        widget.video,
        sortBy: widget.sortBy,
        source: widget.source,
        continuation: widget.continuation,
        initialPage: widget.initialPage,
      ),
      child: widget.list,
    );
  }
}

class CommentsList extends StatelessWidget {
  final bool _scrollable;
  final ScrollPhysics? physics;

  const CommentsList({super.key})
      : _scrollable = false,
        physics = null;
  const CommentsList.scrollable({super.key, this.physics}) : _scrollable = true;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<CommentsCubit, CommentsState>(
      builder: (context, state) {
        final rows = state.comments.comments;
        Widget item(int index) => index == rows.length
            ? CommentsPagination(state: state)
            : SingleCommentView(video: state.video, comment: rows[index]);
        if (_scrollable) {
          return ListView.builder(
            padding: EdgeInsets.zero,
            physics: physics,
            itemCount: rows.length + 1,
            itemBuilder: (_, index) => item(index),
          );
        }
        return Column(children: List.generate(rows.length + 1, item));
      },
    );
  }
}

class CommentsPagination extends StatelessWidget {
  final CommentsState state;

  const CommentsPagination({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final cubit = context.read<CommentsCubit>();
    return Column(
      children: [
        if (state.error.isNotEmpty) Text(state.error),
        if (!state.loadingComments &&
            (state.continuation != null || state.error.isNotEmpty))
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: FilledButton.tonal(
              style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed:
                  state.error.isNotEmpty ? cubit.getComments : cubit.loadMore,
              child:
                  Text(state.error.isNotEmpty ? locals.retry : locals.loadMore),
            ),
          ),
        if (state.loadingComments)
          const Padding(
            padding: EdgeInsets.all(8),
            child: SizedBox(
              height: 20,
              width: 20,
              child: MotionLoadingIndicator(
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          ),
      ],
    );
  }
}
