import 'package:bloc/bloc.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/comments/models/video_comments.dart';

import '../../globals.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../videos/models/watch_video_selection.dart';
import '../services/watch_comment_pages.dart';

part 'comments.freezed.dart';

class CommentsCubit extends Cubit<CommentsState> {
  Future<VideoComments>? _pending;

  CommentsCubit(CommentsState initialState,
      {bool loadInitial = true, Future<VideoComments>? initialRequest})
      : super(loadInitial
            ? initialState
            : _withPage(initialState, initialState.comments)) {
    if (loadInitial) _load(initialRequest);
  }

  factory CommentsCubit.forVideo(
    Video video, {
    String? continuation,
    String? source,
    String? sortBy,
    VideoComments? initialPage,
    CommentsCubit? topPreview,
  }) {
    final initial = CommentsState.init(
      video: video,
      continuation: continuation,
      source: source,
      sortBy: sortBy,
    );
    Future<VideoComments>? initialRequest;
    if (topPreview != null &&
        !topPreview.isClosed &&
        continuation == null &&
        sortBy == 'top' &&
        topPreview.state.sortBy == sortBy &&
        topPreview.state.source == source &&
        sourceKey(topPreview.state.video) == sourceKey(video)) {
      final preview = topPreview.state;
      if (!preview.loadingComments && preview.error.isEmpty) {
        initialPage = preview.comments;
      } else if (preview.continuation == null) {
        initialRequest = topPreview._pending;
      }
    }
    return CommentsCubit(
      initialPage == null
          ? initial
          : initial.copyWith(
              comments: initialPage,
              continuation: initialPage.continuation,
              loadingComments: false,
            ),
      loadInitial: initialPage == null,
      initialRequest: initialRequest,
    );
  }

  static (String, WatchVideoAccount?, WatchVideoAccount?, String?, Object?)
      sourceKey(Video video) {
    final route = video.playbackConnection ?? video.backendPlayback;
    final server = route == null
        ? null
        : route.server.profileId == route.preferredServer.profileId
            ? route.server
            : route.preferredServer;
    return (
      video.videoId,
      video.watchSource,
      server == null ? null : WatchVideoAccount.fromServer(server),
      server == null ? null : WatchCommentPages.connectionKey(server),
      video.playbackSourceId,
    );
  }

  Future<void> loadMore() async {
    if (state.continuation != null) await getComments();
  }

  /// Keep the preview's Top page in step with its separately mounted panel.
  void retainTopPage(VideoComments page) {
    if (isClosed || page.videoId != state.video.videoId) return;
    emit(_withPage(state, page));
  }

  static CommentsState _withPage(CommentsState state, VideoComments page,
      {VideoComments? previous, String? requestedContinuation}) {
    // Only successfully loaded pages consume their cursor. Carry the history
    // with the rows when the Watch panel is closed and opened again.
    final consumed = {
      ...?previous?.consumedContinuations,
      ...page.consumedContinuations,
      if (requestedContinuation != null) requestedContinuation,
    };
    final next = page.continuation;
    final continuation =
        next == null || next.trim().isEmpty || consumed.contains(next)
            ? null
            : next;
    final ids =
        previous?.comments.map((row) => row.commentId).toSet() ?? <String>{};
    return state.copyWith(
        comments: VideoComments(
            page.commentCount ?? previous?.commentCount,
            state.video.videoId,
            continuation,
            [
              ...?previous?.comments,
              for (final row in page.comments)
                if (row.commentId.trim().isEmpty || ids.add(row.commentId)) row,
            ],
            consumedContinuations: consumed),
        loadingComments: false,
        error: '',
        continuation: continuation);
  }

  Future<void> getComments() => _load(null);

  Future<void> _load(Future<VideoComments>? initialRequest) async {
    if (_pending != null || isClosed) return;
    final previous = state;
    emit(state.copyWith(error: '', loadingComments: true));

    try {
      final video = previous.video;
      final route = video.playbackConnection ?? video.backendPlayback;
      final request = initialRequest ??
          (route != null || video.watchSource != null
              ? service.getPlaybackComments(video,
                  continuation: previous.continuation,
                  sortBy: previous.sortBy,
                  source: previous.source)
              : service.getComments(video.videoId,
                  continuation: previous.continuation,
                  sortBy: previous.sortBy,
                  source: previous.source));
      _pending = request;
      final comments = await request;
      // Opening the panel before the preview finished may already have
      // supplied a newer page to this cubit.
      if (isClosed || !state.loadingComments) return;
      emit(_withPage(state, comments,
          previous: previous.comments,
          requestedContinuation: previous.continuation));
    } catch (err) {
      if (!isClosed && state.loadingComments) {
        // Leave the current page and continuation available for retry.
        emit(state.copyWith(
            loadingComments: false,
            error:
                err is InvidiousServiceError ? err.message : err.toString()));
      }
    } finally {
      _pending = null;
    }
  }
}

@freezed
sealed class CommentsState with _$CommentsState {
  const factory CommentsState(
      {required Video video,
      @Default(true) bool loadingComments,
      String? continuation,
      @Default(false) bool continuationLoaded,
      required VideoComments comments,
      @Default('') String error,
      String? source,
      String? sortBy}) = _CommentsState;

  static CommentsState init(
      {required Video video,
      bool? loadingComments,
      String? continuation,
      bool? continuationLoaded,
      String? error,
      String? source,
      String? sortBy}) {
    var comments = VideoComments(0, video.videoId, continuation, []);

    return CommentsState(
        video: video,
        comments: comments,
        loadingComments: loadingComments ?? true,
        continuation: continuation,
        continuationLoaded: continuationLoaded ?? false,
        error: error ?? '',
        source: source,
        sortBy: sortBy);
  }
}
