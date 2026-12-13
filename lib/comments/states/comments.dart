import 'package:bloc/bloc.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/comments/models/video_comments.dart';

import '../../globals.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../videos/models/watch_video_selection.dart';

part 'comments.freezed.dart';

class CommentsCubit extends Cubit<CommentsState> {
  bool _loading = false;

  CommentsCubit(CommentsState initialState, {bool loadInitial = true})
      : super(loadInitial
            ? initialState
            : _withPage(initialState, initialState.comments)) {
    if (loadInitial) onReady();
  }

  factory CommentsCubit.forVideo(
    Video video, {
    String? continuation,
    String? source,
    String? sortBy,
    VideoComments? initialPage,
  }) {
    final initial = CommentsState.init(
      video: video,
      continuation: continuation,
      source: source,
      sortBy: sortBy,
    );
    return CommentsCubit(
      initialPage == null
          ? initial
          : initial.copyWith(
              comments: initialPage,
              continuation: initialPage.continuation,
              loadingComments: false,
            ),
      loadInitial: initialPage == null,
    );
  }

  static (String, WatchVideoAccount?, WatchVideoAccount?, Object?) sourceKey(
      Video video) {
    final route = video.playbackConnection ?? video.backendPlayback;
    final source = route == null
        ? null
        : WatchVideoAccount.fromServer(
            route.server.profileId == route.preferredServer.profileId
                ? route.server
                : route.preferredServer);
    return (video.videoId, video.watchSource, source, video.playbackSourceId);
  }

  void onReady() {
    getComments();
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

  Future<void> getComments() async {
    if (_loading || isClosed) return;
    _loading = true;
    final previous = state;
    emit(state.copyWith(error: '', loadingComments: true));

    try {
      final video = previous.video;
      final route = video.playbackConnection ?? video.backendPlayback;
      final comments = route != null || video.watchSource != null
          ? await service.getPlaybackComments(video,
              continuation: previous.continuation,
              sortBy: previous.sortBy,
              source: previous.source)
          : await service.getComments(video.videoId,
              continuation: previous.continuation,
              sortBy: previous.sortBy,
              source: previous.source);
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
      _loading = false;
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
